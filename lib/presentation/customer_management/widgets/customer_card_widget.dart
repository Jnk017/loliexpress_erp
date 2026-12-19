import 'package:flutter/material.dart';

class CustomerCardWidget extends StatelessWidget {
  const CustomerCardWidget({
    super.key,
    required this.customer,
    required this.onTap,
  });

  final Map<String, dynamic> customer;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final city = customer['location'] as String;
    final contact = customer['contactPerson'] as String;
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: ListTile(
        onTap: onTap,
        title: Text(customer['companyName'] as String),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text([
              if (contact.isNotEmpty) contact,
              if (city.isNotEmpty) city,
              if ((customer['commune'] as String).isNotEmpty)
                customer['commune'] as String,
              if ((customer['quartier'] as String).isNotEmpty)
                customer['quartier'] as String,
              customer['accountStatus'] as String,
            ].join(' · ')),
            if (customer['pricingLabel'] case final String label)
              Chip(label: Text(label)),
          ],
        ),
        trailing: const Icon(Icons.chevron_right),
      ),
    );
  }
}
