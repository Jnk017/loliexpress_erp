import '../../services/role_service.dart';
import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/app_export.dart';
import '../../services/customer_service.dart';
import '../../widgets/custom_bottom_bar.dart';
import '../../widgets/custom_icon_widget.dart';
import 'customer_form.dart';
import 'customer_profile.dart';
import './widgets/customer_card_widget.dart';
import './widgets/customer_pricing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import './widgets/empty_state_widget.dart';
import './widgets/filter_bottom_sheet_widget.dart';

class CustomerManagement extends StatefulWidget {
  const CustomerManagement({super.key});

  @override
  State<CustomerManagement> createState() => _CustomerManagementState();
}

class _CustomerManagementState extends State<CustomerManagement> {
  final TextEditingController _searchController = TextEditingController();

  List<Map<String, dynamic>> _customers = [];
  bool _isLoading = true;
  String? _errorMessage;
  Timer? _debounce;
  String _pricingFilter = 'Tous';
  bool _canApprovePricing = false;
  bool _hasPricingStatuses = false;

  Map<String, dynamic> _currentFilters = {
    'location': 'Tous',
    'commune': 'Tous',
    'quartier': 'Tous',
    'customerTier': 'Tous',
    'accountStatus': 'Tous',
  };

  @override
  void initState() {
    super.initState();
    _searchController.addListener(_onSearchChanged);
    _loadCustomers();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  void _onSearchChanged() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 400), () {
      _loadCustomers();
    });
  }

  Future<void> _loadCustomers() async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final query = _searchController.text.trim();
      final results = await CustomerService.instance.getCustomerDirectory(
        search: query.isNotEmpty ? query : null,
      );
      final directory = <String, Map<String, dynamic>>{};
      var canApprove = false;
      try {
        final pricing = await loadPricingDirectory(
          results.map((row) => row['id'] as String).toList(),
        );
        for (final entry in pricing) {
          directory[entry['customer_id'] as String] = entry;
        }
        canApprove = pricing.any((entry) => entry['can_approve'] == true) ||
            (pricing.isEmpty &&
                await Supabase.instance.client
                        .rpc('pricing_proposal_has_role', params: {
                      'allowed': ['admin', 'manager']
                    }) ==
                    true);
      } catch (_) {
        // The customer directory remains usable if pricing is unavailable.
      }
      if (!mounted) return;
      setState(() {
        _canApprovePricing = canApprove;
        _hasPricingStatuses = directory.isNotEmpty;
        if (!_hasPricingStatuses) _pricingFilter = 'Tous';
        _customers = results
            .map((row) => {
                  ..._mapCustomerToUi(row),
                  if (directory[row['id']] case final pricing?)
                    'pricingLabel': pricingLabel(pricing),
                })
            .toList();
        _applyLocalFilters();
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = 'Impossible de charger les clients.';
        _isLoading = false;
      });
    }
  }

  Map<String, dynamic> _mapCustomerToUi(Map<String, dynamic> raw) {
    final creditLimit = (raw['credit_limit'] as num?)?.toDouble() ?? 0;
    return {
      'id': raw['id'],
      'companyName': raw['company_name'] ?? '',
      'contactPerson': raw['contact_person'] ?? '',
      'location': (raw['city'] as String? ?? '').trim(),
      'commune': (raw['commune'] as String? ?? '').trim(),
      'quartier': (raw['quartier'] as String? ?? '').trim(),
      'customerTier': creditLimit >= 5000000
          ? 'Premium'
          : creditLimit >= 1000000
              ? 'Standard'
              : 'Nouveau',
      'accountStatus': raw['is_active'] == false ? 'Inactif' : 'Actif',
    };
  }

  List<Map<String, dynamic>> _filteredCustomers = [];

  void _applyLocalFilters() {
    _filteredCustomers = _customers.where((customer) {
      final matchesLocation = ['location', 'commune', 'quartier'].every((key) {
        final filter = _currentFilters[key] as String? ?? 'Tous';
        return filter == 'Tous' ||
            (customer[key] as String).toLowerCase() == filter.toLowerCase();
      });

      final matchesTier = _currentFilters['customerTier'] == 'Tous' ||
          customer['customerTier'] == _currentFilters['customerTier'];

      final matchesStatus = _currentFilters['accountStatus'] == 'Tous' ||
          customer['accountStatus'] == _currentFilters['accountStatus'];

      final matchesPricing = switch (_pricingFilter) {
        'Catalogue' => customer['pricingLabel'] == 'Tarifs catalogue',
        'Négocié' =>
          (customer['pricingLabel'] as String?)?.startsWith('Négociés') == true,
        'En attente' => customer['pricingLabel'] == 'Proposition en attente',
        _ => true,
      };
      return matchesLocation && matchesTier && matchesStatus && matchesPricing;
    }).toList();
  }

  Future<void> _onRefresh() async {
    await _loadCustomers();
  }

  void _showFilterBottomSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => FilterBottomSheetWidget(
        currentFilters: _currentFilters,
        customers: _customers,
        onApplyFilters: (filters) {
          setState(() {
            _currentFilters = filters;
            _applyLocalFilters();
          });
        },
      ),
    );
  }

  Future<void> _navigateToCustomerDetail(Map<String, dynamic> customer) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
          builder: (_) =>
              CustomerProfile(customerId: customer['id'] as String)),
    );
    if (mounted) await _loadCustomers();
  }

  bool get _canCreateCustomer {
    final roles = RoleService.instance;
    return ['customers.full', 'customers.manage', 'customers.assigned']
        .any(roles.hasPermission);
  }

  Future<void> _showNewCustomerForm() async {
    final customer = await Navigator.of(context).push<Map<String, dynamic>>(
      MaterialPageRoute(builder: (_) => const CustomerForm()),
    );
    if (!mounted || customer == null) return;
    await _navigateToCustomerDetail(customer);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: AppBar(
        title: const Text('Gestion des clients'),
        actions: [
          if (_canApprovePricing)
            IconButton(
              tooltip: 'Propositions tarifaires',
              icon: const Icon(Icons.fact_check_outlined),
              onPressed: () async {
                await Navigator.of(context).push<void>(MaterialPageRoute(
                  builder: (_) => const PricingReviewQueue(),
                ));
                if (mounted) await _loadCustomers();
              },
            ),
          IconButton(
            icon: const Icon(Icons.filter_list),
            onPressed: _showFilterBottomSheet,
            tooltip: 'Filtrer',
          ),
        ],
      ),
      body: Column(
        children: [
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: theme.colorScheme.surface,
              border: Border(
                bottom: BorderSide(
                  color: theme.colorScheme.outline.withValues(alpha: 0.2),
                ),
              ),
            ),
            child: TextField(
              controller: _searchController,
              decoration: InputDecoration(
                hintText: 'Rechercher un client...',
                prefixIcon: CustomIconWidget(
                  iconName: 'search',
                  size: 20,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                suffixIcon: _searchController.text.isNotEmpty
                    ? IconButton(
                        icon: CustomIconWidget(
                          iconName: 'clear',
                          size: 20,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                        onPressed: () {
                          _searchController.clear();
                        },
                      )
                    : null,
                filled: true,
                fillColor: theme.colorScheme.surface,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(
                    color: theme.colorScheme.outline.withValues(alpha: 0.3),
                  ),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(
                    color: theme.colorScheme.outline.withValues(alpha: 0.3),
                  ),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(
                    color: theme.colorScheme.primary,
                    width: 2,
                  ),
                ),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
              ),
            ),
          ),
          if (_hasPricingStatuses)
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  for (final filter in [
                    'Tous',
                    'Catalogue',
                    'Négocié',
                    'En attente'
                  ])
                    Padding(
                      padding: const EdgeInsetsDirectional.only(end: 8),
                      child: ChoiceChip(
                        label: Text(filter),
                        selected: _pricingFilter == filter,
                        onSelected: (_) => setState(() {
                          _pricingFilter = filter;
                          _applyLocalFilters();
                        }),
                      ),
                    ),
                ],
              ),
            ),
          Expanded(
            child: _buildBody(theme),
          ),
        ],
      ),
      floatingActionButton: _canCreateCustomer &&
              !_isLoading &&
              _errorMessage == null &&
              _filteredCustomers.isNotEmpty
          ? FloatingActionButton(
              onPressed: _showNewCustomerForm,
              tooltip: 'Ajouter un client',
              child: CustomIconWidget(
                iconName: 'add',
                size: 24,
                color: theme.colorScheme.onPrimary,
              ),
            )
          : null,
      bottomNavigationBar: const CustomBottomBar(currentIndex: -1),
    );
  }

  Widget _buildBody(ThemeData theme) {
    if (_isLoading) {
      return const Center(
        child: CircularProgressIndicator(),
      );
    }

    if (_errorMessage != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              CustomIconWidget(
                iconName: 'error_outline',
                size: 64,
                color: theme.colorScheme.error,
              ),
              const SizedBox(height: 16),
              Text(
                'Erreur de chargement',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                _errorMessage!,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 24),
              ElevatedButton.icon(
                onPressed: _loadCustomers,
                icon: CustomIconWidget(
                  iconName: 'refresh',
                  size: 20,
                  color: theme.colorScheme.onPrimary,
                ),
                label: const Text('Réessayer'),
              ),
            ],
          ),
        ),
      );
    }

    if (_filteredCustomers.isEmpty) {
      return EmptyStateWidget(
        onAddCustomer: _canCreateCustomer ? _showNewCustomerForm : null,
      );
    }

    return RefreshIndicator(
      onRefresh: _onRefresh,
      child: ListView.builder(
        itemCount: _filteredCustomers.length,
        itemBuilder: (context, index) {
          final customer = _filteredCustomers[index];
          return CustomerCardWidget(
            customer: customer,
            onTap: () => _navigateToCustomerDetail(customer),
          );
        },
      ),
    );
  }
}
