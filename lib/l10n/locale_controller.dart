import 'package:flutter/widgets.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:intl/date_symbol_data_local.dart';

import 'app_localizations.dart';
import 'message_catalog.dart';

/// Locale state only. Stored records, protocol values and model prompts remain
/// canonical English. Every UI consumer also subscribes to Flutter Localizations.
abstract final class CarCareLocale {
  static Locale locale = resolve(
    WidgetsBinding.instance.platformDispatcher.locale,
  );
  static String get tag => '${locale.languageCode}_MY';
  static AppLocalizations get messages => lookupAppLocalizations(locale);
  static final _missing = <String>{};
  static bool _dateReady = false;
  static Future<void> initialize() async {
    await initializeDateFormatting('en_MY');
    await initializeDateFormatting('ms_MY');
    _dateReady = true;
  }

  static Map<String, String>? _catalog;
  static Locale resolve(Locale device) =>
      Locale(device.languageCode == 'ms' ? 'ms' : 'en', 'MY');
  static Locale parse(String? value) => value == null || value == 'system'
      ? resolve(WidgetsBinding.instance.platformDispatcher.locale)
      : resolve(Locale(value.split(RegExp('[-_]')).first));
  static void set(String value) {
    locale = parse(value);
    Intl.defaultLocale = tag;
    _catalog = null;
  }

  /// For app-owned messages only; never use on names, notes or chat input.
  static String text(String source, {bool reportMissing = true}) {
    if (locale.languageCode != 'ms' || source.isEmpty) return source;
    _catalog ??= messageCatalog(lookupAppLocalizations(locale));
    final translated = _catalog![source];
    if (translated != null) return translated;
    if (reportMissing && _missing.add(source)) {
      // Messages can contain interpolated account data. Log an identifier,
      // not the content; the static audit provides source locations.
      debugPrint('l10n: missing ms_MY message (${source.hashCode})');
    }
    return source;
  }

  static String date(DateTime value) {
    if (!_dateReady) {
      // The bundled local-data initializer installs its maps synchronously;
      // this also supports previews and routes mounted outside the bootstrap.
      initializeDateFormatting();
      _dateReady = true;
    }
    return DateFormat.yMMMd(tag).add_Hm().format(value.toLocal());
  }

  static String number(num value, {int decimals = 0}) =>
      NumberFormat.decimalPatternDigits(
        locale: tag,
        decimalDigits: decimals,
      ).format(value);
  static String currency(num value) => NumberFormat.currency(
    locale: tag,
    name: 'MYR',
    symbol: 'MYR ',
  ).format(value);
}

/// A const-compatible migration adapter for app-owned messages. Its inherited
/// locale dependency rebuilds even dialogs and routes not listening to app state.
class LocalizedText extends StatelessWidget {
  const LocalizedText(
    this.data, {
    super.key,
    this.style,
    this.textAlign,
    this.overflow,
    this.maxLines,
    this.softWrap,
    this.semanticsLabel,
    this.textScaler,
    this.textWidthBasis,
    this.strutStyle,
    this.textDirection,
    this.locale,
    this.selectionColor,
    this.textHeightBehavior,
  });
  final String data;
  final TextStyle? style;
  final TextAlign? textAlign;
  final TextOverflow? overflow;
  final int? maxLines;
  final bool? softWrap;
  final String? semanticsLabel;
  final TextScaler? textScaler;
  final TextWidthBasis? textWidthBasis;
  final StrutStyle? strutStyle;
  final TextDirection? textDirection;
  final Locale? locale;
  final Color? selectionColor;
  final TextHeightBehavior? textHeightBehavior;
  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
    return Text(
      CarCareLocale.text(data),
      style: style,
      textAlign: textAlign,
      overflow: overflow,
      maxLines: maxLines,
      softWrap: softWrap,
      semanticsLabel: semanticsLabel == null
          ? null
          : CarCareLocale.text(semanticsLabel!),
      textScaler: textScaler,
      textWidthBasis: textWidthBasis,
      strutStyle: strutStyle,
      textDirection: textDirection,
      locale: locale,
      selectionColor: selectionColor,
      textHeightBehavior: textHeightBehavior,
    );
  }
}
