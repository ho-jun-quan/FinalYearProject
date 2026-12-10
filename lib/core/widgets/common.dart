import 'package:carcare_mobileapp/l10n/locale_controller.dart';
import 'package:flutter/material.dart';

import '../../l10n/localized_errors.dart';

class ContentList extends StatelessWidget {
  const ContentList({super.key, required this.children, this.maxWidth = 720});
  final List<Widget> children;
  final double maxWidth;
  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: ListView(padding: const EdgeInsets.all(20), children: children),
    ),
  );
}

class MessageCard extends StatelessWidget {
  const MessageCard(
    this.message, {
    super.key,
    this.icon = Icons.info_outline,
    this.action,
  });
  final String message;
  final IconData icon;
  final Widget? action;
  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: Theme.of(context).colorScheme.primary),
          const SizedBox(height: 8),
          LocalizedText(message),
          if (action != null)
            Padding(padding: const EdgeInsets.only(top: 12), child: action!),
        ],
      ),
    ),
  );
}

class SectionTitle extends StatelessWidget {
  const SectionTitle(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 16),
    child: LocalizedText(text, style: Theme.of(context).textTheme.titleLarge),
  );
}

String dateText(DateTime value) {
  return CarCareLocale.date(value);
}

Future<bool> confirmAction(
  BuildContext context,
  String title,
  String message,
) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: LocalizedText(title),
        content: LocalizedText(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const LocalizedText('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const LocalizedText('Confirm'),
          ),
        ],
      ),
    ) ??
    false;

void showError(BuildContext context, Object error) {
  if (context.mounted) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(localizedError(error))));
  }
}

String? requiredValue(String? value) =>
    value == null || value.trim().isEmpty ? 'Required' : null;
String? positiveNumber(String? value) =>
    int.tryParse(value ?? '') == null || int.parse(value!) <= 0
    ? 'Enter a positive whole number'
    : null;
String? mileageValue(String? value) =>
    int.tryParse(value ?? '') == null || int.parse(value!) < 0
    ? 'Enter a non-negative whole number'
    : null;

class FormFieldInput extends StatelessWidget {
  const FormFieldInput(
    this.controller,
    this.label, {
    super.key,
    this.validator = requiredValue,
    this.secret = false,
    this.number = false,
    this.lines = 1,
    this.onChanged,
  });
  final TextEditingController controller;
  final String label;
  final String? Function(String?)? validator;
  final bool secret, number;
  final int lines;
  final ValueChanged<String>? onChanged;
  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: TextFormField(
        controller: controller,
        onChanged: onChanged,
        decoration: InputDecoration(
          labelText: CarCareLocale.text(label),
          border: const OutlineInputBorder(),
        ),
        validator: validator == null
            ? null
            : (value) {
                final result = validator!(value);
                return result == null ? null : CarCareLocale.text(result);
              },
        obscureText: secret,
        autocorrect: !secret,
        enableSuggestions: !secret,
        keyboardType: number
            ? TextInputType.number
            : secret
            ? TextInputType.visiblePassword
            : label.contains('Email')
            ? TextInputType.emailAddress
            : TextInputType.text,
        maxLines: lines,
      ),
    );
  }
}

class AsyncAction extends StatefulWidget {
  const AsyncAction({
    super.key,
    required this.label,
    required this.action,
    this.icon,
  });
  final String label;
  final Future<void> Function()? action;
  final IconData? icon;
  @override
  State<AsyncAction> createState() => _AsyncActionState();
}

class _AsyncActionState extends State<AsyncAction> {
  bool busy = false;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: FilledButton.icon(
      onPressed: busy || widget.action == null
          ? null
          : () async {
              setState(() => busy = true);
              try {
                await widget.action!();
              } catch (error) {
                if (context.mounted) showError(context, error);
              } finally {
                if (mounted) setState(() => busy = false);
              }
            },
      icon: busy
          ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Icon(widget.icon ?? Icons.check),
      label: LocalizedText(widget.label),
    ),
  );
}
