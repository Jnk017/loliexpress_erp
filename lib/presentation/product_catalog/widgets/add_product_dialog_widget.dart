import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:sizer/sizer.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../services/product_service.dart';

class AddProductDialogWidget extends StatefulWidget {
  final Map<String, dynamic>? existingProduct;

  const AddProductDialogWidget({
    super.key,
    this.existingProduct,
  });

  @override
  State<AddProductDialogWidget> createState() => _AddProductDialogWidgetState();
}

class _AddProductDialogWidgetState extends State<AddProductDialogWidget> {
  final _formKey = GlobalKey<FormState>();
  final _productService = ProductService.instance;

  final _nameController = TextEditingController();
  final _skuController = TextEditingController();
  final _barcodeController = TextEditingController();
  final _priceController = TextEditingController();
  final _descriptionController = TextEditingController();
  final _minStockController = TextEditingController();
  PlatformFile? _photo;
  String? _existingImageUrl;
  String _selectedCurrency = 'CDF';
  bool _isAddingCategory = false;
  bool _isPickingPhoto = false;
  bool get _busy => _isSaving || _isAddingCategory || _isPickingPhoto;

  List<Map<String, dynamic>> _categories = [];
  String? _selectedCategoryId;
  String _selectedUnit = 'pièce';
  bool _isLoading = false;
  bool _isSaving = false;
  bool _autoGenerateSku = true;

  bool get _isEditMode => widget.existingProduct != null;

  static const List<String> _units = [
    'pièce',
    'kg',
    'litre',
    'mètre',
    'carton',
    'paquet',
  ];

  @override
  void initState() {
    super.initState();
    _loadCategories();
    if (_isEditMode) {
      _populateFields();
    }
  }

  void _populateFields() {
    final product = widget.existingProduct!;
    _nameController.text = product['name'] ?? '';
    _skuController.text = product['sku'] ?? '';
    _barcodeController.text = product['barcode'] ?? '';
    _priceController.text =
        (product['unit_price'] ?? product['price'] ?? '').toString();
    _descriptionController.text = product['description'] ?? '';
    _minStockController.text = (product['min_stock_level'] ?? 0).toString();
    _existingImageUrl = product['image_url'] as String?;
    _selectedCurrency = product['currency'] == 'USD' ? 'USD' : 'CDF';
    _selectedCategoryId = product['category_id'];
    _selectedUnit = product['unit_of_measure'] ?? 'pièce';
    _autoGenerateSku = false;
  }

  Future<void> _loadCategories() async {
    setState(() => _isLoading = true);
    try {
      final categories = await _productService.getCategories();
      if (!mounted) return;
      setState(() {
        _categories = categories;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _isLoading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Impossible de terminer l’opération. Réessayez.'),
          backgroundColor: Theme.of(context).colorScheme.error,
        ),
      );
    }
  }

  String _generateSku() {
    final name = _nameController.text.trim();
    if (name.isEmpty) return '';
    final prefix =
        name.substring(0, name.length >= 3 ? 3 : name.length).toUpperCase();
    final timestamp =
        DateTime.now().millisecondsSinceEpoch.toString().substring(8);
    return '$prefix-$timestamp';
  }

  Future<void> _saveProduct() async {
    if (_busy || _formKey.currentState?.validate() != true) return;
    setState(() => _isSaving = true);

    final productData = <String, dynamic>{
      'name': _nameController.text.trim(),
      'sku': _autoGenerateSku ? _generateSku() : _skuController.text.trim(),
      'unit_price': _parsePrice(_priceController.text)!,
      'currency': _selectedCurrency,
      'unit_of_measure': _selectedUnit,
      'min_stock_level': int.tryParse(_minStockController.text.trim()) ?? 0,
      'barcode': _optionalText(_barcodeController.text),
      'description': _optionalText(_descriptionController.text),
      'category_id': _selectedCategoryId,
    };

    String? uploadedImage;
    try {
      final photo = _photo;
      if (photo != null) {
        uploadedImage = await _productService.uploadProductImage(
          photo.bytes!,
          photo.extension!.toLowerCase(),
        );
        productData['image_url'] = uploadedImage;
      }
      if (_isEditMode) {
        await _productService.updateProduct(
            widget.existingProduct!['id'], productData);
      } else {
        await _productService.createProduct(productData);
      }

      if (!mounted) return;
      setState(() => _isSaving = false);
      Navigator.of(context).pop(true);
    } on PostgrestException catch (error) {
      if (uploadedImage != null) {
        try {
          await _productService.discardUnusedProductImage(uploadedImage);
        } on StorageException {
          // Keep the database error as the primary failure.
        }
      }
      _showMessage(switch (error.code) {
        '23505' => 'Ce SKU ou ce code-barres est déjà utilisé.',
        '42501' => 'Vous n’avez pas l’autorisation d’enregistrer ce produit.',
        _ => 'Le produit n’a pas pu être enregistré. Réessayez.',
      });
    } on StorageException {
      _showMessage('La photo n’a pas pu être envoyée. Réessayez.');
    } catch (_) {
      _showMessage(
          'Impossible de confirmer l’enregistrement. Vérifiez le catalogue.');
    } finally {
      if (mounted && _isSaving) setState(() => _isSaving = false);
    }
  }

  static double? _parsePrice(String value) =>
      double.tryParse(value.trim().replaceAll(',', '.'));

  static String? _optionalText(String value) =>
      value.trim().isEmpty ? null : value.trim();

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  Future<void> _addCategory() async {
    if (_busy) return;
    final form = GlobalKey<FormState>();
    var name = '';
    final selectedName = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Nouvelle catégorie'),
        content: Form(
          key: form,
          child: TextFormField(
            autofocus: true,
            decoration: const InputDecoration(labelText: 'Nom de la catégorie'),
            onChanged: (value) => name = value.trim(),
            validator: (_) => name.isEmpty ? 'Indiquez un nom.' : null,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () {
              if (form.currentState!.validate()) {
                Navigator.of(dialogContext).pop(name);
              }
            },
            child: const Text('Créer la catégorie'),
          ),
        ],
      ),
    );
    if (!mounted || selectedName == null || _busy) return;
    for (final category in _categories) {
      if ((category['name'] as String).toLowerCase() ==
          selectedName.toLowerCase()) {
        setState(() => _selectedCategoryId = category['id'] as String);
        return;
      }
    }

    setState(() => _isAddingCategory = true);
    try {
      final category = await _productService.createCategory(selectedName);
      if (!mounted) return;
      setState(() {
        _categories = [..._categories, category];
        _selectedCategoryId = category['id'] as String;
      });
    } catch (_) {
      _showMessage('Impossible de créer la catégorie. Réessayez.');
    } finally {
      if (mounted) setState(() => _isAddingCategory = false);
    }
  }

  Future<void> _pickPhoto() async {
    if (_busy) return;
    setState(() => _isPickingPhoto = true);
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ProductService.imageContentTypes.keys.toList(),
        withData: true,
      );
      if (!mounted || result == null) return;
      final file = result.files.single;
      final bytes = file.bytes;
      if (bytes == null ||
          bytes.isEmpty ||
          bytes.length > ProductService.maxImageBytes ||
          !ProductService.imageContentTypes
              .containsKey(file.extension?.toLowerCase())) {
        _showMessage('Choisissez une photo JPG, PNG ou WebP de 5 Mo maximum.');
        return;
      }
      setState(() => _photo = file);
    } catch (_) {
      _showMessage('Impossible d’ouvrir la photo.');
    } finally {
      if (mounted) setState(() => _isPickingPhoto = false);
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _skuController.dispose();
    _barcodeController.dispose();
    _priceController.dispose();
    _descriptionController.dispose();
    _minStockController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return PopScope(
      canPop: !_busy,
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            _isEditMode ? 'Modifier le produit' : 'Ajouter un produit',
          ),
          leading: IconButton(
            icon: const Icon(Icons.close),
            onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          ),
          actions: [
            TextButton(
              onPressed: _busy || _isLoading ? null : _saveProduct,
              child: _isSaving
                  ? SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: colorScheme.primary,
                      ),
                    )
                  : Text(
                      'Enregistrer',
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: colorScheme.primary,
                      ),
                    ),
            ),
          ],
        ),
        body: _isLoading
            ? Center(
                child: CircularProgressIndicator(color: colorScheme.primary),
              )
            : SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(
                  4.w,
                  2.h,
                  4.w,
                  2.h + MediaQuery.paddingOf(context).bottom,
                ),
                child: Form(
                  key: _formKey,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _buildSectionTitle(theme, 'Informations générales'),
                      SizedBox(height: 1.h),
                      _buildNameField(theme),
                      SizedBox(height: 2.h),
                      _buildSkuField(theme),
                      SizedBox(height: 2.h),
                      _buildBarcodeField(theme),
                      SizedBox(height: 2.h),
                      _buildCategoryDropdown(),
                      TextButton.icon(
                        onPressed: _busy ? null : _addCategory,
                        icon: const Icon(Icons.add),
                        label: Text(_isAddingCategory
                            ? 'Création…'
                            : 'Ajouter une catégorie'),
                      ),
                      SizedBox(height: 3.h),
                      _buildSectionTitle(theme, 'Tarification et unités'),
                      SizedBox(height: 1.h),
                      _buildCurrencyDropdown(),
                      SizedBox(height: 2.h),
                      _buildPriceField(),
                      SizedBox(height: 2.h),
                      _buildUnitDropdown(theme, colorScheme),
                      SizedBox(height: 2.h),
                      _buildMinStockField(theme),
                      SizedBox(height: 3.h),
                      _buildSectionTitle(theme, 'Détails supplémentaires'),
                      SizedBox(height: 1.h),
                      _buildDescriptionField(theme),
                      SizedBox(height: 2.h),
                      _buildPhotoField(),
                      SizedBox(height: 4.h),
                      _buildSaveButton(theme, colorScheme),
                      SizedBox(height: 2.h),
                    ],
                  ),
                ),
              ),
      ),
    );
  }

  Widget _buildSectionTitle(ThemeData theme, String title) {
    return Text(
      title,
      style: theme.textTheme.titleMedium?.copyWith(
        fontWeight: FontWeight.w700,
      ),
    );
  }

  Widget _buildNameField(ThemeData theme) {
    return TextFormField(
      controller: _nameController,
      decoration: const InputDecoration(
        labelText: 'Nom du produit *',
        hintText: 'Ex: Coca-Cola 1.5L',
        prefixIcon: Icon(Icons.inventory_2_outlined),
      ),
      textInputAction: TextInputAction.next,
      validator: (value) {
        if (value == null || value.trim().isEmpty) {
          return 'Le nom du produit est requis';
        }
        return null;
      },
    );
  }

  Widget _buildSkuField(ThemeData theme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!_isEditMode)
          Row(
            children: [
              Checkbox(
                value: _autoGenerateSku,
                onChanged: (value) {
                  setState(() => _autoGenerateSku = value ?? true);
                },
              ),
              Text(
                'Générer le SKU automatiquement',
                style: theme.textTheme.bodyMedium,
              ),
            ],
          ),
        if (!_autoGenerateSku || _isEditMode)
          TextFormField(
            controller: _skuController,
            decoration: const InputDecoration(
              labelText: 'SKU',
              hintText: 'Ex: CC-1500-001',
              prefixIcon: Icon(Icons.qr_code),
            ),
            textInputAction: TextInputAction.next,
            validator: (value) {
              if (!_autoGenerateSku &&
                  (value == null || value.trim().isEmpty)) {
                return 'Le SKU est requis si non auto-généré';
              }
              return null;
            },
          ),
      ],
    );
  }

  Widget _buildBarcodeField(ThemeData theme) {
    return TextFormField(
      controller: _barcodeController,
      decoration: const InputDecoration(
        labelText: 'Code-barres (optionnel)',
        hintText: 'Ex: 5449000000996',
        prefixIcon: Icon(Icons.barcode_reader),
      ),
      textInputAction: TextInputAction.next,
      keyboardType: TextInputType.number,
      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
    );
  }

  Widget _buildCategoryDropdown() {
    return DropdownButtonFormField<String>(
      key: ValueKey(_selectedCategoryId),
      isExpanded: true,
      initialValue:
          _categories.any((category) => category['id'] == _selectedCategoryId)
              ? _selectedCategoryId
              : null,
      decoration: const InputDecoration(
        labelText: 'Catégorie',
        prefixIcon: Icon(Icons.category_outlined),
      ),
      items: [
        const DropdownMenuItem<String>(
          value: null,
          child: Text('Aucune catégorie'),
        ),
        ..._categories.map((cat) => DropdownMenuItem<String>(
              value: cat['id'].toString(),
              child: Text(cat['name'] ?? '', overflow: TextOverflow.ellipsis),
            )),
      ],
      onChanged:
          _busy ? null : (value) => setState(() => _selectedCategoryId = value),
    );
  }

  Widget _buildCurrencyDropdown() {
    return DropdownButtonFormField<String>(
      initialValue: _selectedCurrency,
      decoration: const InputDecoration(labelText: 'Devise du prix'),
      items: const [
        DropdownMenuItem(value: 'CDF', child: Text('CDF (franc congolais)')),
        DropdownMenuItem(value: 'USD', child: Text('USD (dollar américain)')),
      ],
      onChanged: _busy
          ? null
          : (value) {
              if (value != null) setState(() => _selectedCurrency = value);
            },
    );
  }

  Widget _buildPriceField() {
    return TextFormField(
      controller: _priceController,
      decoration: InputDecoration(
        labelText: 'Prix unitaire *',
        hintText: 'Ex. 750',
        suffixText: _selectedCurrency,
      ),
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      textInputAction: TextInputAction.next,
      inputFormatters: [
        TextInputFormatter.withFunction((oldValue, newValue) =>
            RegExp(r'^\d{0,8}(?:[.,]\d{0,2})?$').hasMatch(newValue.text)
                ? newValue
                : oldValue),
      ],
      validator: (value) {
        if (value == null || value.trim().isEmpty) {
          return 'Le prix unitaire est requis';
        }
        final price = _parsePrice(value);
        if (price == null ||
            !price.isFinite ||
            price < 0 ||
            price > 99999999.99) {
          return 'Veuillez entrer un prix valide';
        }
        return null;
      },
    );
  }

  Widget _buildUnitDropdown(ThemeData theme, ColorScheme colorScheme) {
    return DropdownButtonFormField<String>(
      initialValue: _selectedUnit,
      decoration: const InputDecoration(
        labelText: 'Unité de mesure',
        prefixIcon: Icon(Icons.straighten),
      ),
      items: _units
          .map((unit) => DropdownMenuItem<String>(
                value: unit,
                child: Text(unit),
              ))
          .toList(),
      onChanged: (value) {
        if (value != null) setState(() => _selectedUnit = value);
      },
    );
  }

  Widget _buildMinStockField(ThemeData theme) {
    return TextFormField(
      controller: _minStockController,
      decoration: const InputDecoration(
        labelText: 'Niveau de stock minimum',
        hintText: 'Ex: 10',
        prefixIcon: Icon(Icons.warning_amber_outlined),
      ),
      keyboardType: TextInputType.number,
      textInputAction: TextInputAction.next,
      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
      validator: (value) {
        if (value == null || value.isEmpty) return null;
        final minimum = int.tryParse(value);
        return minimum == null || minimum > 2147483647
            ? 'Indiquez un seuil de stock valide.'
            : null;
      },
    );
  }

  Widget _buildDescriptionField(ThemeData theme) {
    return TextFormField(
      controller: _descriptionController,
      decoration: const InputDecoration(
        labelText: 'Description (optionnel)',
        hintText: 'Décrivez le produit...',
        prefixIcon: Icon(Icons.description_outlined),
        alignLabelWithHint: true,
      ),
      maxLines: 4,
      textInputAction: TextInputAction.next,
    );
  }

  Widget _buildPhotoField() {
    final photo = _photo;
    final existingUrl = _existingImageUrl;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (photo != null)
          Image.memory(photo.bytes!, height: 120, fit: BoxFit.contain)
        else if (existingUrl != null && existingUrl.isNotEmpty)
          Image.network(existingUrl,
              height: 120,
              fit: BoxFit.contain,
              errorBuilder: (context, error, stackTrace) =>
                  const Icon(Icons.broken_image_outlined)),
        OutlinedButton.icon(
          onPressed: _busy ? null : _pickPhoto,
          icon: const Icon(Icons.add_photo_alternate_outlined),
          label: Text(
              photo == null && (existingUrl == null || existingUrl.isEmpty)
                  ? 'Ajouter une photo'
                  : 'Changer la photo'),
        ),
        const Text('JPG, PNG ou WebP · 5 Mo maximum'),
      ],
    );
  }

  Widget _buildSaveButton(ThemeData theme, ColorScheme colorScheme) {
    return SizedBox(
      width: double.infinity,
      child: ElevatedButton.icon(
        onPressed: _busy || _isLoading ? null : _saveProduct,
        icon: _isSaving
            ? SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: colorScheme.onPrimary,
                ),
              )
            : Icon(
                _isEditMode ? Icons.save : Icons.add,
                color: colorScheme.onPrimary,
              ),
        label: Text(
          _isSaving
              ? 'Enregistrement...'
              : _isEditMode
                  ? 'Mettre à jour le produit'
                  : 'Créer le produit',
          style: theme.textTheme.labelLarge?.copyWith(
            color: colorScheme.onPrimary,
          ),
        ),
        style: ElevatedButton.styleFrom(
          padding: EdgeInsets.symmetric(vertical: 2.h),
        ),
      ),
    );
  }
}
