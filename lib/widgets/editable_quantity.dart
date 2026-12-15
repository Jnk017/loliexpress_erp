import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class EditableQuantity extends StatefulWidget {
  const EditableQuantity(
      {super.key, required this.quantity, required this.onChanged});

  final int quantity;
  final ValueChanged<int> onChanged;

  @override
  State<EditableQuantity> createState() => _EditableQuantityState();
}

class _EditableQuantityState extends State<EditableQuantity> {
  late final _input = TextEditingController(text: widget.quantity.toString());
  late final _focus = FocusNode()..addListener(_restoreOnBlur);

  void _restoreOnBlur() {
    if (!_focus.hasFocus) _input.text = widget.quantity.toString();
  }

  @override
  void didUpdateWidget(EditableQuantity oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.quantity != oldWidget.quantity &&
        int.tryParse(_input.text) != widget.quantity) {
      _input.text = widget.quantity.toString();
    }
  }

  @override
  void dispose() {
    _focus.dispose();
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TextField(
        controller: _input,
        focusNode: _focus,
        textAlign: TextAlign.center,
        inputFormatters: [
          FilteringTextInputFormatter.digitsOnly,
          LengthLimitingTextInputFormatter(6)
        ],
        decoration: const InputDecoration(
            labelText: 'Qté', isDense: true, contentPadding: EdgeInsets.all(5)),
        keyboardType: TextInputType.number,
        onChanged: (text) {
          final quantity = int.tryParse(text);
          if (quantity != null && quantity > 0) widget.onChanged(quantity);
        },
      );
}
