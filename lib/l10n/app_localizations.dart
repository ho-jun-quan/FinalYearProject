import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' as intl;

import 'app_localizations_en.dart';
import 'app_localizations_ms.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppLocalizations
/// returned by `AppLocalizations.of(context)`.
///
/// Applications need to include `AppLocalizations.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'l10n/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: AppLocalizations.localizationsDelegates,
///   supportedLocales: AppLocalizations.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the AppLocalizations.supportedLocales
/// property.
abstract class AppLocalizations {
  AppLocalizations(String locale)
    : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static AppLocalizations of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations)!;
  }

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegate, GlobalCupertinoLocalizations.delegate,
  /// and GlobalWidgetsLocalizations.delegate.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
        delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[
    Locale('en'),
    Locale('en', 'MY'),
    Locale('ms'),
    Locale('ms', 'MY'),
  ];

  /// No description provided for @message0000.
  ///
  /// In en_MY, this message translates to:
  /// **'Home'**
  String get message0000;

  /// No description provided for @message0001.
  ///
  /// In en_MY, this message translates to:
  /// **'Service Intervals'**
  String get message0001;

  /// No description provided for @message0002.
  ///
  /// In en_MY, this message translates to:
  /// **'Notifications'**
  String get message0002;

  /// No description provided for @message0003.
  ///
  /// In en_MY, this message translates to:
  /// **'Settings'**
  String get message0003;

  /// No description provided for @message0004.
  ///
  /// In en_MY, this message translates to:
  /// **'Account profile'**
  String get message0004;

  /// No description provided for @message0005.
  ///
  /// In en_MY, this message translates to:
  /// **'Account & profile'**
  String get message0005;

  /// No description provided for @message0006.
  ///
  /// In en_MY, this message translates to:
  /// **'Signed out'**
  String get message0006;

  /// No description provided for @message0007.
  ///
  /// In en_MY, this message translates to:
  /// **'Vehicle management'**
  String get message0007;

  /// No description provided for @message0008.
  ///
  /// In en_MY, this message translates to:
  /// **'Scanner management'**
  String get message0008;

  /// No description provided for @message0009.
  ///
  /// In en_MY, this message translates to:
  /// **'Select a vehicle and assign its scanner'**
  String get message0009;

  /// No description provided for @message0010.
  ///
  /// In en_MY, this message translates to:
  /// **'Bookings & emergency drafts'**
  String get message0010;

  /// No description provided for @message0011.
  ///
  /// In en_MY, this message translates to:
  /// **'Cloud sync'**
  String get message0011;

  /// No description provided for @message0012.
  ///
  /// In en_MY, this message translates to:
  /// **'Sign in to sync your account records'**
  String get message0012;

  /// No description provided for @message0013.
  ///
  /// In en_MY, this message translates to:
  /// **'Appearance'**
  String get message0013;

  /// No description provided for @message0014.
  ///
  /// In en_MY, this message translates to:
  /// **'Theme'**
  String get message0014;

  /// No description provided for @message0015.
  ///
  /// In en_MY, this message translates to:
  /// **'System'**
  String get message0015;

  /// No description provided for @message0016.
  ///
  /// In en_MY, this message translates to:
  /// **'Light'**
  String get message0016;

  /// No description provided for @message0017.
  ///
  /// In en_MY, this message translates to:
  /// **'Dark'**
  String get message0017;

  /// No description provided for @message0018.
  ///
  /// In en_MY, this message translates to:
  /// **'Preferred accent colour'**
  String get message0018;

  /// No description provided for @message0019.
  ///
  /// In en_MY, this message translates to:
  /// **'Red'**
  String get message0019;

  /// No description provided for @message0020.
  ///
  /// In en_MY, this message translates to:
  /// **'Blue'**
  String get message0020;

  /// No description provided for @message0021.
  ///
  /// In en_MY, this message translates to:
  /// **'Green'**
  String get message0021;

  /// No description provided for @message0022.
  ///
  /// In en_MY, this message translates to:
  /// **'Purple'**
  String get message0022;

  /// No description provided for @message0023.
  ///
  /// In en_MY, this message translates to:
  /// **'Orange'**
  String get message0023;

  /// No description provided for @message0024.
  ///
  /// In en_MY, this message translates to:
  /// **'Preferences'**
  String get message0024;

  /// No description provided for @message0025.
  ///
  /// In en_MY, this message translates to:
  /// **'Automatic GPS Updates'**
  String get message0025;

  /// No description provided for @message0026.
  ///
  /// In en_MY, this message translates to:
  /// **'Share emergency journey updates with the assigned workshop, including in the background when device permissions allow.'**
  String get message0026;

  /// No description provided for @message0027.
  ///
  /// In en_MY, this message translates to:
  /// **'Device notifications'**
  String get message0027;

  /// No description provided for @message0028.
  ///
  /// In en_MY, this message translates to:
  /// **'Critical fault alerts remain enabled. Device permissions and sound settings apply.'**
  String get message0028;

  /// No description provided for @message0029.
  ///
  /// In en_MY, this message translates to:
  /// **'Language preference'**
  String get message0029;

  /// No description provided for @message0030.
  ///
  /// In en_MY, this message translates to:
  /// **'Privacy & integrations'**
  String get message0030;

  /// No description provided for @message0031.
  ///
  /// In en_MY, this message translates to:
  /// **'Sign out'**
  String get message0031;

  /// No description provided for @message0032.
  ///
  /// In en_MY, this message translates to:
  /// **'Sign in'**
  String get message0032;

  /// No description provided for @message0033.
  ///
  /// In en_MY, this message translates to:
  /// **'Create account'**
  String get message0033;

  /// No description provided for @message0034.
  ///
  /// In en_MY, this message translates to:
  /// **'Full name'**
  String get message0034;

  /// No description provided for @message0035.
  ///
  /// In en_MY, this message translates to:
  /// **'Email address'**
  String get message0035;

  /// No description provided for @message0036.
  ///
  /// In en_MY, this message translates to:
  /// **'Password'**
  String get message0036;

  /// No description provided for @message0037.
  ///
  /// In en_MY, this message translates to:
  /// **'Confirm password'**
  String get message0037;

  /// No description provided for @message0038.
  ///
  /// In en_MY, this message translates to:
  /// **'Show password'**
  String get message0038;

  /// No description provided for @message0039.
  ///
  /// In en_MY, this message translates to:
  /// **'Hide password'**
  String get message0039;

  /// No description provided for @message0040.
  ///
  /// In en_MY, this message translates to:
  /// **'Forgot password?'**
  String get message0040;

  /// No description provided for @message0041.
  ///
  /// In en_MY, this message translates to:
  /// **'Reset password'**
  String get message0041;

  /// No description provided for @message0042.
  ///
  /// In en_MY, this message translates to:
  /// **'New password'**
  String get message0042;

  /// No description provided for @message0043.
  ///
  /// In en_MY, this message translates to:
  /// **'Confirm new password'**
  String get message0043;

  /// No description provided for @message0044.
  ///
  /// In en_MY, this message translates to:
  /// **'Recovery code'**
  String get message0044;

  /// No description provided for @message0045.
  ///
  /// In en_MY, this message translates to:
  /// **'Send recovery code'**
  String get message0045;

  /// No description provided for @message0046.
  ///
  /// In en_MY, this message translates to:
  /// **'Verify email'**
  String get message0046;

  /// No description provided for @message0047.
  ///
  /// In en_MY, this message translates to:
  /// **'Email verification'**
  String get message0047;

  /// No description provided for @message0048.
  ///
  /// In en_MY, this message translates to:
  /// **'Resend verification email'**
  String get message0048;

  /// No description provided for @message0049.
  ///
  /// In en_MY, this message translates to:
  /// **'Account & Profile'**
  String get message0049;

  /// No description provided for @message0050.
  ///
  /// In en_MY, this message translates to:
  /// **'Profile'**
  String get message0050;

  /// No description provided for @message0051.
  ///
  /// In en_MY, this message translates to:
  /// **'Save profile'**
  String get message0051;

  /// No description provided for @message0052.
  ///
  /// In en_MY, this message translates to:
  /// **'Phone (optional)'**
  String get message0052;

  /// No description provided for @message0053.
  ///
  /// In en_MY, this message translates to:
  /// **'Delete account'**
  String get message0053;

  /// No description provided for @message0054.
  ///
  /// In en_MY, this message translates to:
  /// **'Cancel'**
  String get message0054;

  /// No description provided for @message0055.
  ///
  /// In en_MY, this message translates to:
  /// **'Confirm'**
  String get message0055;

  /// No description provided for @message0056.
  ///
  /// In en_MY, this message translates to:
  /// **'Close'**
  String get message0056;

  /// No description provided for @message0057.
  ///
  /// In en_MY, this message translates to:
  /// **'Save'**
  String get message0057;

  /// No description provided for @message0058.
  ///
  /// In en_MY, this message translates to:
  /// **'Delete'**
  String get message0058;

  /// No description provided for @message0059.
  ///
  /// In en_MY, this message translates to:
  /// **'Edit'**
  String get message0059;

  /// No description provided for @message0060.
  ///
  /// In en_MY, this message translates to:
  /// **'Retry'**
  String get message0060;

  /// No description provided for @message0061.
  ///
  /// In en_MY, this message translates to:
  /// **'Refresh'**
  String get message0061;

  /// No description provided for @message0062.
  ///
  /// In en_MY, this message translates to:
  /// **'Continue'**
  String get message0062;

  /// No description provided for @message0063.
  ///
  /// In en_MY, this message translates to:
  /// **'Back'**
  String get message0063;

  /// No description provided for @message0064.
  ///
  /// In en_MY, this message translates to:
  /// **'Done'**
  String get message0064;

  /// No description provided for @message0065.
  ///
  /// In en_MY, this message translates to:
  /// **'Required'**
  String get message0065;

  /// No description provided for @message0066.
  ///
  /// In en_MY, this message translates to:
  /// **'Enter a positive whole number'**
  String get message0066;

  /// No description provided for @message0067.
  ///
  /// In en_MY, this message translates to:
  /// **'Enter a non-negative whole number'**
  String get message0067;

  /// No description provided for @message0068.
  ///
  /// In en_MY, this message translates to:
  /// **'Welcome to CarCare'**
  String get message0068;

  /// No description provided for @message0069.
  ///
  /// In en_MY, this message translates to:
  /// **'Vehicles'**
  String get message0069;

  /// No description provided for @message0070.
  ///
  /// In en_MY, this message translates to:
  /// **'Vehicle'**
  String get message0070;

  /// No description provided for @message0071.
  ///
  /// In en_MY, this message translates to:
  /// **'Add vehicle'**
  String get message0071;

  /// No description provided for @message0072.
  ///
  /// In en_MY, this message translates to:
  /// **'Edit vehicle'**
  String get message0072;

  /// No description provided for @message0073.
  ///
  /// In en_MY, this message translates to:
  /// **'Delete vehicle'**
  String get message0073;

  /// No description provided for @message0074.
  ///
  /// In en_MY, this message translates to:
  /// **'Save vehicle'**
  String get message0074;

  /// No description provided for @message0075.
  ///
  /// In en_MY, this message translates to:
  /// **'Select vehicle'**
  String get message0075;

  /// No description provided for @message0076.
  ///
  /// In en_MY, this message translates to:
  /// **'Selected vehicle'**
  String get message0076;

  /// No description provided for @message0077.
  ///
  /// In en_MY, this message translates to:
  /// **'Make'**
  String get message0077;

  /// No description provided for @message0078.
  ///
  /// In en_MY, this message translates to:
  /// **'Model'**
  String get message0078;

  /// No description provided for @message0079.
  ///
  /// In en_MY, this message translates to:
  /// **'Year'**
  String get message0079;

  /// No description provided for @message0080.
  ///
  /// In en_MY, this message translates to:
  /// **'Registration number'**
  String get message0080;

  /// No description provided for @message0081.
  ///
  /// In en_MY, this message translates to:
  /// **'Plate number'**
  String get message0081;

  /// No description provided for @message0082.
  ///
  /// In en_MY, this message translates to:
  /// **'Mileage (km)'**
  String get message0082;

  /// No description provided for @message0083.
  ///
  /// In en_MY, this message translates to:
  /// **'Vehicle details'**
  String get message0083;

  /// No description provided for @message0084.
  ///
  /// In en_MY, this message translates to:
  /// **'Update vehicle mileage'**
  String get message0084;

  /// No description provided for @message0085.
  ///
  /// In en_MY, this message translates to:
  /// **'Create service appointment'**
  String get message0085;

  /// No description provided for @message0086.
  ///
  /// In en_MY, this message translates to:
  /// **'Diagnostic details'**
  String get message0086;

  /// No description provided for @message0087.
  ///
  /// In en_MY, this message translates to:
  /// **'Critical vehicle fault'**
  String get message0087;

  /// No description provided for @message0088.
  ///
  /// In en_MY, this message translates to:
  /// **'Acknowledge'**
  String get message0088;

  /// No description provided for @message0089.
  ///
  /// In en_MY, this message translates to:
  /// **'Acknowledge & prepare emergency request'**
  String get message0089;

  /// No description provided for @message0090.
  ///
  /// In en_MY, this message translates to:
  /// **'Critical fault warning'**
  String get message0090;

  /// No description provided for @message0091.
  ///
  /// In en_MY, this message translates to:
  /// **'Detected DTCs'**
  String get message0091;

  /// No description provided for @message0092.
  ///
  /// In en_MY, this message translates to:
  /// **'No DTCs reported.'**
  String get message0092;

  /// No description provided for @message0093.
  ///
  /// In en_MY, this message translates to:
  /// **'Information'**
  String get message0093;

  /// No description provided for @message0094.
  ///
  /// In en_MY, this message translates to:
  /// **'Warning'**
  String get message0094;

  /// No description provided for @message0095.
  ///
  /// In en_MY, this message translates to:
  /// **'Severe'**
  String get message0095;

  /// No description provided for @message0096.
  ///
  /// In en_MY, this message translates to:
  /// **'Critical'**
  String get message0096;

  /// No description provided for @message0097.
  ///
  /// In en_MY, this message translates to:
  /// **'High'**
  String get message0097;

  /// No description provided for @message0098.
  ///
  /// In en_MY, this message translates to:
  /// **'Medium'**
  String get message0098;

  /// No description provided for @message0099.
  ///
  /// In en_MY, this message translates to:
  /// **'Low'**
  String get message0099;

  /// No description provided for @message0100.
  ///
  /// In en_MY, this message translates to:
  /// **'Undetermined'**
  String get message0100;

  /// No description provided for @message0101.
  ///
  /// In en_MY, this message translates to:
  /// **'System:'**
  String get message0101;

  /// No description provided for @message0102.
  ///
  /// In en_MY, this message translates to:
  /// **'Severity:'**
  String get message0102;

  /// No description provided for @message0103.
  ///
  /// In en_MY, this message translates to:
  /// **'Driving recommendation:'**
  String get message0103;

  /// No description provided for @message0104.
  ///
  /// In en_MY, this message translates to:
  /// **'Source:'**
  String get message0104;

  /// No description provided for @message0105.
  ///
  /// In en_MY, this message translates to:
  /// **'Stop immediately when safe. If stationary, avoid driving. Stop and repair.'**
  String get message0105;

  /// No description provided for @message0106.
  ///
  /// In en_MY, this message translates to:
  /// **'Reference: Yes — normally. This is not a driving safety guarantee.'**
  String get message0106;

  /// No description provided for @message0107.
  ///
  /// In en_MY, this message translates to:
  /// **'Reference: Caution — short, gentle trips. Arrange repair.'**
  String get message0107;

  /// No description provided for @message0108.
  ///
  /// In en_MY, this message translates to:
  /// **'Description not available in the local reference'**
  String get message0108;

  /// No description provided for @message0109.
  ///
  /// In en_MY, this message translates to:
  /// **'Unknown fault: severity and driving safety are undetermined. Seek vehicle-specific workshop diagnosis.'**
  String get message0109;

  /// No description provided for @message0110.
  ///
  /// In en_MY, this message translates to:
  /// **'Computer'**
  String get message0110;

  /// No description provided for @message0111.
  ///
  /// In en_MY, this message translates to:
  /// **'Ignition'**
  String get message0111;

  /// No description provided for @message0112.
  ///
  /// In en_MY, this message translates to:
  /// **'Fuel'**
  String get message0112;

  /// No description provided for @message0113.
  ///
  /// In en_MY, this message translates to:
  /// **'Transmission'**
  String get message0113;

  /// No description provided for @message0114.
  ///
  /// In en_MY, this message translates to:
  /// **'Emissions'**
  String get message0114;

  /// No description provided for @message0115.
  ///
  /// In en_MY, this message translates to:
  /// **'Brakes'**
  String get message0115;

  /// No description provided for @message0116.
  ///
  /// In en_MY, this message translates to:
  /// **'Engine'**
  String get message0116;

  /// No description provided for @message0117.
  ///
  /// In en_MY, this message translates to:
  /// **'Body'**
  String get message0117;

  /// No description provided for @message0118.
  ///
  /// In en_MY, this message translates to:
  /// **'Chassis'**
  String get message0118;

  /// No description provided for @message0119.
  ///
  /// In en_MY, this message translates to:
  /// **'Network'**
  String get message0119;

  /// No description provided for @message0120.
  ///
  /// In en_MY, this message translates to:
  /// **'Service due'**
  String get message0120;

  /// No description provided for @message0121.
  ///
  /// In en_MY, this message translates to:
  /// **'Due soon'**
  String get message0121;

  /// No description provided for @message0122.
  ///
  /// In en_MY, this message translates to:
  /// **'On track'**
  String get message0122;

  /// No description provided for @message0123.
  ///
  /// In en_MY, this message translates to:
  /// **'Engine oil'**
  String get message0123;

  /// No description provided for @message0124.
  ///
  /// In en_MY, this message translates to:
  /// **'Oil filter'**
  String get message0124;

  /// No description provided for @message0125.
  ///
  /// In en_MY, this message translates to:
  /// **'Air filter'**
  String get message0125;

  /// No description provided for @message0126.
  ///
  /// In en_MY, this message translates to:
  /// **'Cabin filter'**
  String get message0126;

  /// No description provided for @message0127.
  ///
  /// In en_MY, this message translates to:
  /// **'Brake fluid'**
  String get message0127;

  /// No description provided for @message0128.
  ///
  /// In en_MY, this message translates to:
  /// **'Coolant'**
  String get message0128;

  /// No description provided for @message0129.
  ///
  /// In en_MY, this message translates to:
  /// **'Spark plugs'**
  String get message0129;

  /// No description provided for @message0130.
  ///
  /// In en_MY, this message translates to:
  /// **'Timing belt'**
  String get message0130;

  /// No description provided for @message0131.
  ///
  /// In en_MY, this message translates to:
  /// **'Transmission fluid'**
  String get message0131;

  /// No description provided for @message0132.
  ///
  /// In en_MY, this message translates to:
  /// **'Battery'**
  String get message0132;

  /// No description provided for @message0133.
  ///
  /// In en_MY, this message translates to:
  /// **'Tyres'**
  String get message0133;

  /// No description provided for @message0134.
  ///
  /// In en_MY, this message translates to:
  /// **'Maintenance'**
  String get message0134;

  /// No description provided for @message0135.
  ///
  /// In en_MY, this message translates to:
  /// **'Service history'**
  String get message0135;

  /// No description provided for @message0136.
  ///
  /// In en_MY, this message translates to:
  /// **'Add interval'**
  String get message0136;

  /// No description provided for @message0137.
  ///
  /// In en_MY, this message translates to:
  /// **'Edit interval'**
  String get message0137;

  /// No description provided for @message0138.
  ///
  /// In en_MY, this message translates to:
  /// **'Save interval'**
  String get message0138;

  /// No description provided for @message0139.
  ///
  /// In en_MY, this message translates to:
  /// **'Record service'**
  String get message0139;

  /// No description provided for @message0140.
  ///
  /// In en_MY, this message translates to:
  /// **'Service date'**
  String get message0140;

  /// No description provided for @message0141.
  ///
  /// In en_MY, this message translates to:
  /// **'Service notes'**
  String get message0141;

  /// No description provided for @message0142.
  ///
  /// In en_MY, this message translates to:
  /// **'Remarks'**
  String get message0142;

  /// No description provided for @message0143.
  ///
  /// In en_MY, this message translates to:
  /// **'Notes (optional)'**
  String get message0143;

  /// No description provided for @message0144.
  ///
  /// In en_MY, this message translates to:
  /// **'Requested service'**
  String get message0144;

  /// No description provided for @message0145.
  ///
  /// In en_MY, this message translates to:
  /// **'Workshop preference'**
  String get message0145;

  /// No description provided for @message0146.
  ///
  /// In en_MY, this message translates to:
  /// **'Search workshops'**
  String get message0146;

  /// No description provided for @message0147.
  ///
  /// In en_MY, this message translates to:
  /// **'Zoom in'**
  String get message0147;

  /// No description provided for @message0148.
  ///
  /// In en_MY, this message translates to:
  /// **'Zoom out'**
  String get message0148;

  /// No description provided for @message0149.
  ///
  /// In en_MY, this message translates to:
  /// **'Show nearby workshops'**
  String get message0149;

  /// No description provided for @message0150.
  ///
  /// In en_MY, this message translates to:
  /// **'Show my location'**
  String get message0150;

  /// No description provided for @message0151.
  ///
  /// In en_MY, this message translates to:
  /// **'Workshops'**
  String get message0151;

  /// No description provided for @message0152.
  ///
  /// In en_MY, this message translates to:
  /// **'Select workshop'**
  String get message0152;

  /// No description provided for @message0153.
  ///
  /// In en_MY, this message translates to:
  /// **'Workshop details'**
  String get message0153;

  /// No description provided for @message0154.
  ///
  /// In en_MY, this message translates to:
  /// **'Get directions'**
  String get message0154;

  /// No description provided for @message0155.
  ///
  /// In en_MY, this message translates to:
  /// **'Open navigation'**
  String get message0155;

  /// No description provided for @message0156.
  ///
  /// In en_MY, this message translates to:
  /// **'Emergency assistance'**
  String get message0156;

  /// No description provided for @message0157.
  ///
  /// In en_MY, this message translates to:
  /// **'Emergency request'**
  String get message0157;

  /// No description provided for @message0158.
  ///
  /// In en_MY, this message translates to:
  /// **'Request emergency assistance'**
  String get message0158;

  /// No description provided for @message0159.
  ///
  /// In en_MY, this message translates to:
  /// **'Submit request'**
  String get message0159;

  /// No description provided for @message0160.
  ///
  /// In en_MY, this message translates to:
  /// **'Submit booking'**
  String get message0160;

  /// No description provided for @message0161.
  ///
  /// In en_MY, this message translates to:
  /// **'Save draft'**
  String get message0161;

  /// No description provided for @message0162.
  ///
  /// In en_MY, this message translates to:
  /// **'Booking details'**
  String get message0162;

  /// No description provided for @message0163.
  ///
  /// In en_MY, this message translates to:
  /// **'Bookings'**
  String get message0163;

  /// No description provided for @message0164.
  ///
  /// In en_MY, this message translates to:
  /// **'Appointment details'**
  String get message0164;

  /// No description provided for @message0165.
  ///
  /// In en_MY, this message translates to:
  /// **'Cancel appointment'**
  String get message0165;

  /// No description provided for @message0166.
  ///
  /// In en_MY, this message translates to:
  /// **'Cancel booking'**
  String get message0166;

  /// No description provided for @message0167.
  ///
  /// In en_MY, this message translates to:
  /// **'Reschedule'**
  String get message0167;

  /// No description provided for @message0168.
  ///
  /// In en_MY, this message translates to:
  /// **'Pending'**
  String get message0168;

  /// No description provided for @message0169.
  ///
  /// In en_MY, this message translates to:
  /// **'Accepted'**
  String get message0169;

  /// No description provided for @message0170.
  ///
  /// In en_MY, this message translates to:
  /// **'Rejected'**
  String get message0170;

  /// No description provided for @message0171.
  ///
  /// In en_MY, this message translates to:
  /// **'Completed'**
  String get message0171;

  /// No description provided for @message0172.
  ///
  /// In en_MY, this message translates to:
  /// **'Cancelled'**
  String get message0172;

  /// No description provided for @message0173.
  ///
  /// In en_MY, this message translates to:
  /// **'Draft'**
  String get message0173;

  /// No description provided for @message0174.
  ///
  /// In en_MY, this message translates to:
  /// **'Distance'**
  String get message0174;

  /// No description provided for @message0175.
  ///
  /// In en_MY, this message translates to:
  /// **'Location'**
  String get message0175;

  /// No description provided for @message0176.
  ///
  /// In en_MY, this message translates to:
  /// **'GPS location'**
  String get message0176;

  /// No description provided for @message0177.
  ///
  /// In en_MY, this message translates to:
  /// **'Share location'**
  String get message0177;

  /// No description provided for @message0178.
  ///
  /// In en_MY, this message translates to:
  /// **'Stop sharing'**
  String get message0178;

  /// No description provided for @message0179.
  ///
  /// In en_MY, this message translates to:
  /// **'AI Health Summary'**
  String get message0179;

  /// No description provided for @message0180.
  ///
  /// In en_MY, this message translates to:
  /// **'Generate'**
  String get message0180;

  /// No description provided for @message0181.
  ///
  /// In en_MY, this message translates to:
  /// **'Generate / Refresh'**
  String get message0181;

  /// No description provided for @message0182.
  ///
  /// In en_MY, this message translates to:
  /// **'CarCare response'**
  String get message0182;

  /// No description provided for @message0183.
  ///
  /// In en_MY, this message translates to:
  /// **'Based on recorded readings and local fault-code explanations.'**
  String get message0183;

  /// No description provided for @message0184.
  ///
  /// In en_MY, this message translates to:
  /// **'Review recorded details'**
  String get message0184;

  /// No description provided for @message0185.
  ///
  /// In en_MY, this message translates to:
  /// **'RPM-only model output. Other summary sections use saved facts and fixed rules.'**
  String get message0185;

  /// No description provided for @message0186.
  ///
  /// In en_MY, this message translates to:
  /// **'No issue was identified by the available fixed rules. This is not a diagnosis.'**
  String get message0186;

  /// No description provided for @message0187.
  ///
  /// In en_MY, this message translates to:
  /// **'No saved codes to explain. Active status and scan completeness are unknown.'**
  String get message0187;

  /// No description provided for @message0188.
  ///
  /// In en_MY, this message translates to:
  /// **'No due item in your saved intervals. Follow the manufacturer service schedule.'**
  String get message0188;

  /// No description provided for @message0189.
  ///
  /// In en_MY, this message translates to:
  /// **'Uncertainty notes'**
  String get message0189;

  /// No description provided for @message0190.
  ///
  /// In en_MY, this message translates to:
  /// **'ChatML prompt preview'**
  String get message0190;

  /// No description provided for @message0191.
  ///
  /// In en_MY, this message translates to:
  /// **'Vehicle ChatML prompt'**
  String get message0191;

  /// No description provided for @message0192.
  ///
  /// In en_MY, this message translates to:
  /// **'Preview response'**
  String get message0192;

  /// No description provided for @message0193.
  ///
  /// In en_MY, this message translates to:
  /// **'Use recorded data'**
  String get message0193;

  /// No description provided for @message0194.
  ///
  /// In en_MY, this message translates to:
  /// **'Manual prompt response'**
  String get message0194;

  /// No description provided for @message0195.
  ///
  /// In en_MY, this message translates to:
  /// **'Delete message'**
  String get message0195;

  /// No description provided for @message0196.
  ///
  /// In en_MY, this message translates to:
  /// **'Ask about this vehicle'**
  String get message0196;

  /// No description provided for @message0197.
  ///
  /// In en_MY, this message translates to:
  /// **'What do my recorded fault codes mean?'**
  String get message0197;

  /// No description provided for @message0198.
  ///
  /// In en_MY, this message translates to:
  /// **'Send'**
  String get message0198;

  /// No description provided for @message0199.
  ///
  /// In en_MY, this message translates to:
  /// **'Clear chat'**
  String get message0199;

  /// No description provided for @message0200.
  ///
  /// In en_MY, this message translates to:
  /// **'Model settings'**
  String get message0200;

  /// No description provided for @message0201.
  ///
  /// In en_MY, this message translates to:
  /// **'HTTPS model URL'**
  String get message0201;

  /// No description provided for @message0202.
  ///
  /// In en_MY, this message translates to:
  /// **'Download model'**
  String get message0202;

  /// No description provided for @message0203.
  ///
  /// In en_MY, this message translates to:
  /// **'Cancel download'**
  String get message0203;

  /// No description provided for @message0204.
  ///
  /// In en_MY, this message translates to:
  /// **'Delete model'**
  String get message0204;

  /// No description provided for @message0205.
  ///
  /// In en_MY, this message translates to:
  /// **'Engine RPM'**
  String get message0205;

  /// No description provided for @message0206.
  ///
  /// In en_MY, this message translates to:
  /// **'Fuel level'**
  String get message0206;

  /// No description provided for @message0207.
  ///
  /// In en_MY, this message translates to:
  /// **'Engine speed'**
  String get message0207;

  /// No description provided for @message0208.
  ///
  /// In en_MY, this message translates to:
  /// **'Connect'**
  String get message0208;

  /// No description provided for @message0209.
  ///
  /// In en_MY, this message translates to:
  /// **'Disconnect'**
  String get message0209;

  /// No description provided for @message0210.
  ///
  /// In en_MY, this message translates to:
  /// **'Scan'**
  String get message0210;

  /// No description provided for @message0211.
  ///
  /// In en_MY, this message translates to:
  /// **'Scan for devices'**
  String get message0211;

  /// No description provided for @message0212.
  ///
  /// In en_MY, this message translates to:
  /// **'Connect scanner'**
  String get message0212;

  /// No description provided for @message0213.
  ///
  /// In en_MY, this message translates to:
  /// **'Disconnect scanner'**
  String get message0213;

  /// No description provided for @message0214.
  ///
  /// In en_MY, this message translates to:
  /// **'Read fault codes'**
  String get message0214;

  /// No description provided for @message0215.
  ///
  /// In en_MY, this message translates to:
  /// **'Clear fault codes'**
  String get message0215;

  /// No description provided for @message0216.
  ///
  /// In en_MY, this message translates to:
  /// **'Live telemetry'**
  String get message0216;

  /// No description provided for @message0217.
  ///
  /// In en_MY, this message translates to:
  /// **'Background monitoring'**
  String get message0217;

  /// No description provided for @message0218.
  ///
  /// In en_MY, this message translates to:
  /// **'CarCare scanner monitoring'**
  String get message0218;

  /// No description provided for @message0219.
  ///
  /// In en_MY, this message translates to:
  /// **'Critical vehicle faults'**
  String get message0219;

  /// No description provided for @message0220.
  ///
  /// In en_MY, this message translates to:
  /// **'CarCare updates'**
  String get message0220;

  /// No description provided for @message0221.
  ///
  /// In en_MY, this message translates to:
  /// **'Severe vehicle fault alerts'**
  String get message0221;

  /// No description provided for @message0222.
  ///
  /// In en_MY, this message translates to:
  /// **'Vehicle fault alerts'**
  String get message0222;

  /// No description provided for @message0223.
  ///
  /// In en_MY, this message translates to:
  /// **'Measured ECU faults; codes are not a diagnosis.'**
  String get message0223;

  /// No description provided for @message0224.
  ///
  /// In en_MY, this message translates to:
  /// **'Clear notification history'**
  String get message0224;

  /// No description provided for @message0225.
  ///
  /// In en_MY, this message translates to:
  /// **'Clear notification history?'**
  String get message0225;

  /// No description provided for @message0226.
  ///
  /// In en_MY, this message translates to:
  /// **'This only clears local alert history; it does not clear vehicle fault codes.'**
  String get message0226;

  /// No description provided for @message0227.
  ///
  /// In en_MY, this message translates to:
  /// **'No notifications'**
  String get message0227;

  /// No description provided for @message0228.
  ///
  /// In en_MY, this message translates to:
  /// **'No notifications yet.'**
  String get message0228;

  /// No description provided for @message0229.
  ///
  /// In en_MY, this message translates to:
  /// **'Mark all as read'**
  String get message0229;

  /// No description provided for @message0230.
  ///
  /// In en_MY, this message translates to:
  /// **'Sync now'**
  String get message0230;

  /// No description provided for @message0231.
  ///
  /// In en_MY, this message translates to:
  /// **'Offline'**
  String get message0231;

  /// No description provided for @message0232.
  ///
  /// In en_MY, this message translates to:
  /// **'Online'**
  String get message0232;

  /// No description provided for @message0233.
  ///
  /// In en_MY, this message translates to:
  /// **'Loading…'**
  String get message0233;

  /// No description provided for @message0234.
  ///
  /// In en_MY, this message translates to:
  /// **'Loading...'**
  String get message0234;

  /// No description provided for @message0235.
  ///
  /// In en_MY, this message translates to:
  /// **'Not available'**
  String get message0235;

  /// No description provided for @message0236.
  ///
  /// In en_MY, this message translates to:
  /// **'Not recorded'**
  String get message0236;

  /// No description provided for @message0237.
  ///
  /// In en_MY, this message translates to:
  /// **'Unknown'**
  String get message0237;

  /// No description provided for @message0238.
  ///
  /// In en_MY, this message translates to:
  /// **'Signed out - offline features available. Data is saved on this device.'**
  String get message0238;

  /// No description provided for @message0239.
  ///
  /// In en_MY, this message translates to:
  /// **'Monitoring reported a serious warning. Stop in a safe place and seek qualified assistance. Follow the vehicle warning instructions.'**
  String get message0239;

  /// No description provided for @message0240.
  ///
  /// In en_MY, this message translates to:
  /// **'These readings alone do not establish whether the vehicle is healthy.'**
  String get message0240;

  /// No description provided for @message0241.
  ///
  /// In en_MY, this message translates to:
  /// **'Some readings are old; they do not describe the vehicle now.'**
  String get message0241;

  /// No description provided for @message0242.
  ///
  /// In en_MY, this message translates to:
  /// **'This is an explanation of manually supplied data, not a live scanner assessment.'**
  String get message0242;

  /// No description provided for @message0243.
  ///
  /// In en_MY, this message translates to:
  /// **'Reading timestamps were not supplied.'**
  String get message0243;

  /// No description provided for @message0244.
  ///
  /// In en_MY, this message translates to:
  /// **'A DTC scan is missing, so faults cannot be ruled out.'**
  String get message0244;

  /// No description provided for @message0245.
  ///
  /// In en_MY, this message translates to:
  /// **'A scan without reported codes does not rule out a fault.'**
  String get message0245;

  /// No description provided for @message0246.
  ///
  /// In en_MY, this message translates to:
  /// **'A qualified mechanic should promptly confirm the reported condition. If a serious warning is showing now, stop safely and seek assistance.'**
  String get message0246;

  /// No description provided for @message0247.
  ///
  /// In en_MY, this message translates to:
  /// **'Follow the vehicle service schedule. If you notice symptoms or a warning light, ask a qualified mechanic to assess the vehicle.'**
  String get message0247;

  /// No description provided for @message0248.
  ///
  /// In en_MY, this message translates to:
  /// **'Your saved schedule includes maintenance that is due or approaching its threshold. Confirm the service history with your service provider.'**
  String get message0248;

  /// No description provided for @message0249.
  ///
  /// In en_MY, this message translates to:
  /// **'Its current status is unknown.'**
  String get message0249;

  /// No description provided for @message0250.
  ///
  /// In en_MY, this message translates to:
  /// **'More codes are available in the recorded details.'**
  String get message0250;

  /// No description provided for @message0251.
  ///
  /// In en_MY, this message translates to:
  /// **'Notification permission not granted. Enable it in Android Settings.'**
  String get message0251;

  /// No description provided for @message0252.
  ///
  /// In en_MY, this message translates to:
  /// **'Account'**
  String get message0252;

  /// No description provided for @message0253.
  ///
  /// In en_MY, this message translates to:
  /// **'Account details'**
  String get message0253;

  /// No description provided for @message0254.
  ///
  /// In en_MY, this message translates to:
  /// **'App permission settings'**
  String get message0254;

  /// No description provided for @message0255.
  ///
  /// In en_MY, this message translates to:
  /// **'Apply selected profile?'**
  String get message0255;

  /// No description provided for @message0256.
  ///
  /// In en_MY, this message translates to:
  /// **'Appointment date & time'**
  String get message0256;

  /// No description provided for @message0257.
  ///
  /// In en_MY, this message translates to:
  /// **'Arrival is calculated automatically when a registered workshop accepts your online request.'**
  String get message0257;

  /// No description provided for @message0258.
  ///
  /// In en_MY, this message translates to:
  /// **'Ask about RPM, fuel, mileage, recorded DTCs or due maintenance. History is saved on this device for this account and vehicle. Only supported RPM questions use the installed model.'**
  String get message0258;

  /// No description provided for @message0259.
  ///
  /// In en_MY, this message translates to:
  /// **'Availability is checked again when you submit.'**
  String get message0259;

  /// No description provided for @message0260.
  ///
  /// In en_MY, this message translates to:
  /// **'Based on the supplied facts and local code explanations. These values have not been verified by a scanner.'**
  String get message0260;

  /// No description provided for @message0261.
  ///
  /// In en_MY, this message translates to:
  /// **'Broadcast to nearby workshops (25 km)'**
  String get message0261;

  /// No description provided for @message0262.
  ///
  /// In en_MY, this message translates to:
  /// **'By sending this request, you consent to sharing GPS with the assigned workshop. The initial location is shared once even when Automatic GPS Updates are off. You can submit if location permission is denied.'**
  String get message0262;

  /// No description provided for @message0263.
  ///
  /// In en_MY, this message translates to:
  /// **'CarCare could not start. Check the account configuration, connection and local storage, then retry. Your local data has not been reset.'**
  String get message0263;

  /// No description provided for @message0264.
  ///
  /// In en_MY, this message translates to:
  /// **'Change password'**
  String get message0264;

  /// No description provided for @message0265.
  ///
  /// In en_MY, this message translates to:
  /// **'Check status'**
  String get message0265;

  /// No description provided for @message0266.
  ///
  /// In en_MY, this message translates to:
  /// **'Choose a different password with uppercase and lowercase letters, a number and a symbol.'**
  String get message0266;

  /// No description provided for @message0267.
  ///
  /// In en_MY, this message translates to:
  /// **'Choose a registered workshop'**
  String get message0267;

  /// No description provided for @message0268.
  ///
  /// In en_MY, this message translates to:
  /// **'Choose an available time'**
  String get message0268;

  /// No description provided for @message0269.
  ///
  /// In en_MY, this message translates to:
  /// **'Clear Chat'**
  String get message0269;

  /// No description provided for @message0270.
  ///
  /// In en_MY, this message translates to:
  /// **'Code descriptions are a local lookup, not an AI diagnosis. Unknown or manufacturer-specific codes require workshop documentation. Alarms obey Android sound and notification settings.'**
  String get message0270;

  /// No description provided for @message0271.
  ///
  /// In en_MY, this message translates to:
  /// **'Configure'**
  String get message0271;

  /// No description provided for @message0272.
  ///
  /// In en_MY, this message translates to:
  /// **'Connection profile'**
  String get message0272;

  /// No description provided for @message0273.
  ///
  /// In en_MY, this message translates to:
  /// **'Copy diagnostic transcript'**
  String get message0273;

  /// No description provided for @message0274.
  ///
  /// In en_MY, this message translates to:
  /// **'Correct odometer'**
  String get message0274;

  /// No description provided for @message0275.
  ///
  /// In en_MY, this message translates to:
  /// **'Could not save your favourite. Please try again.'**
  String get message0275;

  /// No description provided for @message0276.
  ///
  /// In en_MY, this message translates to:
  /// **'Disconnect before changing the profile.'**
  String get message0276;

  /// No description provided for @message0277.
  ///
  /// In en_MY, this message translates to:
  /// **'Download the verified model'**
  String get message0277;

  /// No description provided for @message0278.
  ///
  /// In en_MY, this message translates to:
  /// **'Draft saved on this device. It has not been submitted.'**
  String get message0278;

  /// No description provided for @message0279.
  ///
  /// In en_MY, this message translates to:
  /// **'Draft saved on this device. Nothing was sent to a workshop.'**
  String get message0279;

  /// No description provided for @message0280.
  ///
  /// In en_MY, this message translates to:
  /// **'Email verification and password recovery are unavailable until a real email service is configured.'**
  String get message0280;

  /// No description provided for @message0281.
  ///
  /// In en_MY, this message translates to:
  /// **'Emergency service request'**
  String get message0281;

  /// No description provided for @message0282.
  ///
  /// In en_MY, this message translates to:
  /// **'Favourites only'**
  String get message0282;

  /// No description provided for @message0283.
  ///
  /// In en_MY, this message translates to:
  /// **'Finding your location. You can still choose a workshop.'**
  String get message0283;

  /// No description provided for @message0284.
  ///
  /// In en_MY, this message translates to:
  /// **'Forget scanner for this vehicle'**
  String get message0284;

  /// No description provided for @message0285.
  ///
  /// In en_MY, this message translates to:
  /// **'Fuel level is not defined by the recovered EMS700 profile.'**
  String get message0285;

  /// No description provided for @message0286.
  ///
  /// In en_MY, this message translates to:
  /// **'Full reply is retained in the diagnostic transcript.'**
  String get message0286;

  /// No description provided for @message0287.
  ///
  /// In en_MY, this message translates to:
  /// **'Generated offline · limited to this recorded RPM'**
  String get message0287;

  /// No description provided for @message0288.
  ///
  /// In en_MY, this message translates to:
  /// **'I understand this cannot be undone.'**
  String get message0288;

  /// No description provided for @message0289.
  ///
  /// In en_MY, this message translates to:
  /// **'Import GGUF'**
  String get message0289;

  /// No description provided for @message0290.
  ///
  /// In en_MY, this message translates to:
  /// **'Include my GPS location'**
  String get message0290;

  /// No description provided for @message0291.
  ///
  /// In en_MY, this message translates to:
  /// **'Install bundled model'**
  String get message0291;

  /// No description provided for @message0292.
  ///
  /// In en_MY, this message translates to:
  /// **'Keep account'**
  String get message0292;

  /// No description provided for @message0293.
  ///
  /// In en_MY, this message translates to:
  /// **'Keep me signed in on this device for up to 30 days.'**
  String get message0293;

  /// No description provided for @message0294.
  ///
  /// In en_MY, this message translates to:
  /// **'Last service date'**
  String get message0294;

  /// No description provided for @message0295.
  ///
  /// In en_MY, this message translates to:
  /// **'List'**
  String get message0295;

  /// No description provided for @message0296.
  ///
  /// In en_MY, this message translates to:
  /// **'Live Vehicle Telemetry'**
  String get message0296;

  /// No description provided for @message0297.
  ///
  /// In en_MY, this message translates to:
  /// **'Load model'**
  String get message0297;

  /// No description provided for @message0298.
  ///
  /// In en_MY, this message translates to:
  /// **'My profile'**
  String get message0298;

  /// No description provided for @message0299.
  ///
  /// In en_MY, this message translates to:
  /// **'My vehicles'**
  String get message0299;

  /// No description provided for @message0300.
  ///
  /// In en_MY, this message translates to:
  /// **'Nearby workshop (portal required)'**
  String get message0300;

  /// No description provided for @message0301.
  ///
  /// In en_MY, this message translates to:
  /// **'Nearest workshops first. Distances are straight-line estimates in kilometres.'**
  String get message0301;

  /// No description provided for @message0302.
  ///
  /// In en_MY, this message translates to:
  /// **'No archived vehicles.'**
  String get message0302;

  /// No description provided for @message0303.
  ///
  /// In en_MY, this message translates to:
  /// **'No locally recorded telemetry samples were available.'**
  String get message0303;

  /// No description provided for @message0304.
  ///
  /// In en_MY, this message translates to:
  /// **'OBD2 connection profile'**
  String get message0304;

  /// No description provided for @message0305.
  ///
  /// In en_MY, this message translates to:
  /// **'Open Task 1 diagnostic console'**
  String get message0305;

  /// No description provided for @message0306.
  ///
  /// In en_MY, this message translates to:
  /// **'OpenStreetMap attribution'**
  String get message0306;

  /// No description provided for @message0307.
  ///
  /// In en_MY, this message translates to:
  /// **'Optional. GPS is captured when saving; coordinates are stored in this draft only.'**
  String get message0307;

  /// No description provided for @message0308.
  ///
  /// In en_MY, this message translates to:
  /// **'Password recovery unavailable'**
  String get message0308;

  /// No description provided for @message0309.
  ///
  /// In en_MY, this message translates to:
  /// **'Paste a system/user prompt to explain manually supplied data. This preview does not change saved readings. Any assistant example is ignored.'**
  String get message0309;

  /// No description provided for @message0310.
  ///
  /// In en_MY, this message translates to:
  /// **'Preparing your offline explanation…'**
  String get message0310;

  /// No description provided for @message0311.
  ///
  /// In en_MY, this message translates to:
  /// **'Reconnect'**
  String get message0311;

  /// No description provided for @message0312.
  ///
  /// In en_MY, this message translates to:
  /// **'Recorded RPM replay and facts'**
  String get message0312;

  /// No description provided for @message0313.
  ///
  /// In en_MY, this message translates to:
  /// **'Recorded Vehicle Information'**
  String get message0313;

  /// No description provided for @message0314.
  ///
  /// In en_MY, this message translates to:
  /// **'Refresh availability'**
  String get message0314;

  /// No description provided for @message0315.
  ///
  /// In en_MY, this message translates to:
  /// **'Refresh history'**
  String get message0315;

  /// No description provided for @message0316.
  ///
  /// In en_MY, this message translates to:
  /// **'Refresh stored records'**
  String get message0316;

  /// No description provided for @message0317.
  ///
  /// In en_MY, this message translates to:
  /// **'Remember me'**
  String get message0317;

  /// No description provided for @message0318.
  ///
  /// In en_MY, this message translates to:
  /// **'Remove interval'**
  String get message0318;

  /// No description provided for @message0319.
  ///
  /// In en_MY, this message translates to:
  /// **'Reset After Service'**
  String get message0319;

  /// No description provided for @message0320.
  ///
  /// In en_MY, this message translates to:
  /// **'Restore'**
  String get message0320;

  /// No description provided for @message0321.
  ///
  /// In en_MY, this message translates to:
  /// **'Retrieve DTCs'**
  String get message0321;

  /// No description provided for @message0322.
  ///
  /// In en_MY, this message translates to:
  /// **'Retry location'**
  String get message0322;

  /// No description provided for @message0323.
  ///
  /// In en_MY, this message translates to:
  /// **'Retry map'**
  String get message0323;

  /// No description provided for @message0324.
  ///
  /// In en_MY, this message translates to:
  /// **'Reuse existing interval'**
  String get message0324;

  /// No description provided for @message0325.
  ///
  /// In en_MY, this message translates to:
  /// **'Run ECU diagnostics'**
  String get message0325;

  /// No description provided for @message0326.
  ///
  /// In en_MY, this message translates to:
  /// **'Save local draft'**
  String get message0326;

  /// No description provided for @message0327.
  ///
  /// In en_MY, this message translates to:
  /// **'Selected workshop (manual draft)'**
  String get message0327;

  /// No description provided for @message0328.
  ///
  /// In en_MY, this message translates to:
  /// **'Send another code'**
  String get message0328;

  /// No description provided for @message0329.
  ///
  /// In en_MY, this message translates to:
  /// **'Service appointments & history'**
  String get message0329;

  /// No description provided for @message0330.
  ///
  /// In en_MY, this message translates to:
  /// **'Show List'**
  String get message0330;

  /// No description provided for @message0331.
  ///
  /// In en_MY, this message translates to:
  /// **'Some map tiles could not load. Check your connection or use List.'**
  String get message0331;

  /// No description provided for @message0332.
  ///
  /// In en_MY, this message translates to:
  /// **'Some optional adapter metadata is unavailable; see transcript.'**
  String get message0332;

  /// No description provided for @message0333.
  ///
  /// In en_MY, this message translates to:
  /// **'This app uses accounts stored on this device. Email verification and password recovery are unavailable until a real email service is connected. No recovery email can be sent. If you know your password, change it from your profile.'**
  String get message0333;

  /// No description provided for @message0334.
  ///
  /// In en_MY, this message translates to:
  /// **'Toyota profile guide'**
  String get message0334;

  /// No description provided for @message0335.
  ///
  /// In en_MY, this message translates to:
  /// **'Transport method'**
  String get message0335;

  /// No description provided for @message0336.
  ///
  /// In en_MY, this message translates to:
  /// **'Understood'**
  String get message0336;

  /// No description provided for @message0337.
  ///
  /// In en_MY, this message translates to:
  /// **'Unload model'**
  String get message0337;

  /// No description provided for @message0338.
  ///
  /// In en_MY, this message translates to:
  /// **'Update interval'**
  String get message0338;

  /// No description provided for @message0339.
  ///
  /// In en_MY, this message translates to:
  /// **'Use a different email'**
  String get message0339;

  /// No description provided for @message0340.
  ///
  /// In en_MY, this message translates to:
  /// **'Use at least 8 characters, including uppercase and lowercase letters, a number and a symbol.'**
  String get message0340;

  /// No description provided for @message0341.
  ///
  /// In en_MY, this message translates to:
  /// **'Use the HTTPS location supplied with the Task 3 model. Downloads and imports must match its SHA-256; other model files are rejected.'**
  String get message0341;

  /// No description provided for @message0342.
  ///
  /// In en_MY, this message translates to:
  /// **'Use while parked with ignition ON. Close other OBD apps before connecting.'**
  String get message0342;

  /// No description provided for @message0343.
  ///
  /// In en_MY, this message translates to:
  /// **'Vehicle connection unavailable'**
  String get message0343;

  /// No description provided for @message0344.
  ///
  /// In en_MY, this message translates to:
  /// **'Vehicles, service intervals, completed services and recorded diagnostics sync with your account. Scanner pairing, preferences and chats stay on this device. Booking drafts are sent only when you submit them.'**
  String get message0344;

  /// No description provided for @message0345.
  ///
  /// In en_MY, this message translates to:
  /// **'View service appointments'**
  String get message0345;

  /// No description provided for @message0346.
  ///
  /// In en_MY, this message translates to:
  /// **'Your initial GPS location will be shared once if permission is granted. Enable Automatic GPS Updates to keep your assigned workshop updated during this request. You can confirm with updates off.'**
  String get message0346;

  /// No description provided for @message0347.
  ///
  /// In en_MY, this message translates to:
  /// **'Connecting to the saved scanner. Tap to view status.'**
  String get message0347;

  /// No description provided for @message0348.
  ///
  /// In en_MY, this message translates to:
  /// **'Stop monitoring'**
  String get message0348;

  /// No description provided for @message0349.
  ///
  /// In en_MY, this message translates to:
  /// **'Silence alert'**
  String get message0349;

  /// No description provided for @message0350.
  ///
  /// In en_MY, this message translates to:
  /// **'Stop immediately when safe. If stationary, avoid driving.'**
  String get message0350;

  /// No description provided for @message0351.
  ///
  /// In en_MY, this message translates to:
  /// **'Pending warning:'**
  String get message0351;

  /// No description provided for @message0352.
  ///
  /// In en_MY, this message translates to:
  /// **'Manufacturer-specific: meaning can vary by vehicle; this is the reference meaning.'**
  String get message0352;

  /// No description provided for @message0353.
  ///
  /// In en_MY, this message translates to:
  /// **'Selected maintenance items:'**
  String get message0353;

  /// No description provided for @message0354.
  ///
  /// In en_MY, this message translates to:
  /// **'Air & fuel'**
  String get message0354;

  /// No description provided for @message0355.
  ///
  /// In en_MY, this message translates to:
  /// **'Injection'**
  String get message0355;

  /// No description provided for @message0356.
  ///
  /// In en_MY, this message translates to:
  /// **'Idle & speed'**
  String get message0356;

  /// No description provided for @message0357.
  ///
  /// In en_MY, this message translates to:
  /// **'Chassis & brakes'**
  String get message0357;

  /// No description provided for @message0358.
  ///
  /// In en_MY, this message translates to:
  /// **'Module network'**
  String get message0358;

  /// No description provided for @message0359.
  ///
  /// In en_MY, this message translates to:
  /// **'Enter a name between 2 and 80 characters.'**
  String get message0359;

  /// No description provided for @message0360.
  ///
  /// In en_MY, this message translates to:
  /// **'Enter a valid email address.'**
  String get message0360;

  /// No description provided for @message0361.
  ///
  /// In en_MY, this message translates to:
  /// **'Use 8–128 characters with upper/lowercase, a number and a symbol.'**
  String get message0361;

  /// No description provided for @message0362.
  ///
  /// In en_MY, this message translates to:
  /// **'Passwords must match.'**
  String get message0362;

  /// No description provided for @message0363.
  ///
  /// In en_MY, this message translates to:
  /// **'You'**
  String get message0363;

  /// No description provided for @message0364.
  ///
  /// In en_MY, this message translates to:
  /// **'Upcoming'**
  String get message0364;

  /// No description provided for @message0365.
  ///
  /// In en_MY, this message translates to:
  /// **'Overdue'**
  String get message0365;

  /// No description provided for @message0366.
  ///
  /// In en_MY, this message translates to:
  /// **'Vehicle chat'**
  String get message0366;

  /// No description provided for @message0367.
  ///
  /// In en_MY, this message translates to:
  /// **'Maintenance items (optional)'**
  String get message0367;

  /// No description provided for @message0368.
  ///
  /// In en_MY, this message translates to:
  /// **'No maintenance items configured for this vehicle.'**
  String get message0368;

  /// No description provided for @message0369.
  ///
  /// In en_MY, this message translates to:
  /// **'No alerts yet. Service reminders and reported vehicle faults will appear here.'**
  String get message0369;

  /// No description provided for @message0370.
  ///
  /// In en_MY, this message translates to:
  /// **'Add your first vehicle to start monitoring and planning maintenance.'**
  String get message0370;

  /// No description provided for @message0371.
  ///
  /// In en_MY, this message translates to:
  /// **'Add and select a vehicle in Settings first.'**
  String get message0371;

  /// No description provided for @message0372.
  ///
  /// In en_MY, this message translates to:
  /// **'Add and select a vehicle in Settings before creating a request.'**
  String get message0372;

  /// No description provided for @message0373.
  ///
  /// In en_MY, this message translates to:
  /// **'Add and select a vehicle to configure service intervals.'**
  String get message0373;

  /// No description provided for @message0374.
  ///
  /// In en_MY, this message translates to:
  /// **'Add or select a vehicle to view its health summary.'**
  String get message0374;

  /// No description provided for @message0375.
  ///
  /// In en_MY, this message translates to:
  /// **'Archived vehicles'**
  String get message0375;

  /// No description provided for @message0376.
  ///
  /// In en_MY, this message translates to:
  /// **'Attached diagnostic snapshot'**
  String get message0376;

  /// No description provided for @message0377.
  ///
  /// In en_MY, this message translates to:
  /// **'Clear search'**
  String get message0377;

  /// No description provided for @message0378.
  ///
  /// In en_MY, this message translates to:
  /// **'Configure maintenance item'**
  String get message0378;

  /// No description provided for @message0379.
  ///
  /// In en_MY, this message translates to:
  /// **'Confirmation is pending. Retrying sends the same saved request, not a new appointment.'**
  String get message0379;

  /// No description provided for @message0380.
  ///
  /// In en_MY, this message translates to:
  /// **'Connect / Reconnect'**
  String get message0380;

  /// No description provided for @message0381.
  ///
  /// In en_MY, this message translates to:
  /// **'Connect to Supabase to load archived vehicles.'**
  String get message0381;

  /// No description provided for @message0382.
  ///
  /// In en_MY, this message translates to:
  /// **'DTC explanations'**
  String get message0382;

  /// No description provided for @message0383.
  ///
  /// In en_MY, this message translates to:
  /// **'DTCs and live vehicle readings are automatically shared with the workshop.'**
  String get message0383;

  /// No description provided for @message0384.
  ///
  /// In en_MY, this message translates to:
  /// **'Diagnostic trouble codes'**
  String get message0384;

  /// No description provided for @message0385.
  ///
  /// In en_MY, this message translates to:
  /// **'Discover scanners'**
  String get message0385;

  /// No description provided for @message0386.
  ///
  /// In en_MY, this message translates to:
  /// **'Favourite Workshops'**
  String get message0386;

  /// No description provided for @message0387.
  ///
  /// In en_MY, this message translates to:
  /// **'For immediate danger, contact emergency services or roadside assistance. A request does not guarantee that assistance is on its way.'**
  String get message0387;

  /// No description provided for @message0388.
  ///
  /// In en_MY, this message translates to:
  /// **'Generic Auto Detect'**
  String get message0388;

  /// No description provided for @message0389.
  ///
  /// In en_MY, this message translates to:
  /// **'Maintenance recommendations'**
  String get message0389;

  /// No description provided for @message0390.
  ///
  /// In en_MY, this message translates to:
  /// **'Model status'**
  String get message0390;

  /// No description provided for @message0391.
  ///
  /// In en_MY, this message translates to:
  /// **'Monitoring'**
  String get message0391;

  /// No description provided for @message0392.
  ///
  /// In en_MY, this message translates to:
  /// **'Navigate to workshop'**
  String get message0392;

  /// No description provided for @message0393.
  ///
  /// In en_MY, this message translates to:
  /// **'No DTCs reported by this successful scan. This is not a guarantee of mechanical health.'**
  String get message0393;

  /// No description provided for @message0394.
  ///
  /// In en_MY, this message translates to:
  /// **'No changes waiting to upload.'**
  String get message0394;

  /// No description provided for @message0395.
  ///
  /// In en_MY, this message translates to:
  /// **'No completed services have been recorded.'**
  String get message0395;

  /// No description provided for @message0396.
  ///
  /// In en_MY, this message translates to:
  /// **'No past or cancelled records.'**
  String get message0396;

  /// No description provided for @message0397.
  ///
  /// In en_MY, this message translates to:
  /// **'No registered workshops match your search.'**
  String get message0397;

  /// No description provided for @message0398.
  ///
  /// In en_MY, this message translates to:
  /// **'No stored ECU scan. Connect the saved scanner to read real fault data.'**
  String get message0398;

  /// No description provided for @message0399.
  ///
  /// In en_MY, this message translates to:
  /// **'No successful telemetry saved. Unsupported values are not recorded.'**
  String get message0399;

  /// No description provided for @message0400.
  ///
  /// In en_MY, this message translates to:
  /// **'No upcoming local drafts.'**
  String get message0400;

  /// No description provided for @message0401.
  ///
  /// In en_MY, this message translates to:
  /// **'No vehicles yet. Add a vehicle to start tracking its service history.'**
  String get message0401;

  /// No description provided for @message0402.
  ///
  /// In en_MY, this message translates to:
  /// **'Observed issues'**
  String get message0402;

  /// No description provided for @message0403.
  ///
  /// In en_MY, this message translates to:
  /// **'Offline explanations are not enabled in this setup. Your stored facts remain available.'**
  String get message0403;

  /// No description provided for @message0404.
  ///
  /// In en_MY, this message translates to:
  /// **'Past drafts & history'**
  String get message0404;

  /// No description provided for @message0405.
  ///
  /// In en_MY, this message translates to:
  /// **'Read current fault codes'**
  String get message0405;

  /// No description provided for @message0406.
  ///
  /// In en_MY, this message translates to:
  /// **'Real ECU readings'**
  String get message0406;

  /// No description provided for @message0407.
  ///
  /// In en_MY, this message translates to:
  /// **'Recorded customer & vehicle'**
  String get message0407;

  /// No description provided for @message0408.
  ///
  /// In en_MY, this message translates to:
  /// **'Recorded readings'**
  String get message0408;

  /// No description provided for @message0409.
  ///
  /// In en_MY, this message translates to:
  /// **'Refresh alerts'**
  String get message0409;

  /// No description provided for @message0410.
  ///
  /// In en_MY, this message translates to:
  /// **'Refresh arrival estimate'**
  String get message0410;

  /// No description provided for @message0411.
  ///
  /// In en_MY, this message translates to:
  /// **'Refresh saved readings'**
  String get message0411;

  /// No description provided for @message0412.
  ///
  /// In en_MY, this message translates to:
  /// **'Refresh workshop status'**
  String get message0412;

  /// No description provided for @message0413.
  ///
  /// In en_MY, this message translates to:
  /// **'Registered Workshops'**
  String get message0413;

  /// No description provided for @message0414.
  ///
  /// In en_MY, this message translates to:
  /// **'Request'**
  String get message0414;

  /// No description provided for @message0415.
  ///
  /// In en_MY, this message translates to:
  /// **'Retry pending request'**
  String get message0415;

  /// No description provided for @message0416.
  ///
  /// In en_MY, this message translates to:
  /// **'Save odometer correction'**
  String get message0416;

  /// No description provided for @message0417.
  ///
  /// In en_MY, this message translates to:
  /// **'Saved telemetry'**
  String get message0417;

  /// No description provided for @message0418.
  ///
  /// In en_MY, this message translates to:
  /// **'Select a date to see available timeslots.'**
  String get message0418;

  /// No description provided for @message0419.
  ///
  /// In en_MY, this message translates to:
  /// **'Stored readings describe when they were recorded. They cannot establish the vehicle’s current health or permission to drive.'**
  String get message0419;

  /// No description provided for @message0420.
  ///
  /// In en_MY, this message translates to:
  /// **'This workshop has no complete one-hour timeslots on this date. Choose another date or workshop.'**
  String get message0420;

  /// No description provided for @message0421.
  ///
  /// In en_MY, this message translates to:
  /// **'Use cloud record'**
  String get message0421;

  /// No description provided for @message0422.
  ///
  /// In en_MY, this message translates to:
  /// **'Use saved device changes'**
  String get message0422;

  /// No description provided for @message0423.
  ///
  /// In en_MY, this message translates to:
  /// **'Workshop service progress'**
  String get message0423;

  /// No description provided for @message0424.
  ///
  /// In en_MY, this message translates to:
  /// **'Your current location'**
  String get message0424;

  /// No description provided for @message0425.
  ///
  /// In en_MY, this message translates to:
  /// **'Emergency GPS sharing'**
  String get message0425;

  /// No description provided for @message0426.
  ///
  /// In en_MY, this message translates to:
  /// **'Sharing location with your assigned workshop'**
  String get message0426;

  /// No description provided for @message0427.
  ///
  /// In en_MY, this message translates to:
  /// **'A matching ECU reply was observed earlier in this attempt; latest communication failed.'**
  String get message0427;

  /// No description provided for @message0428.
  ///
  /// In en_MY, this message translates to:
  /// **'For urgent danger, use your local emergency number or contact roadside assistance directly. A local emergency draft does not contact a dispatcher.'**
  String get message0428;

  /// No description provided for @message0429.
  ///
  /// In en_MY, this message translates to:
  /// **'A severe recorded fault triggered this workflow. Review the vehicle condition and contact assistance directly if needed. This draft does not dispatch help.'**
  String get message0429;

  /// No description provided for @message0430.
  ///
  /// In en_MY, this message translates to:
  /// **'Nearby workshop discovery, availability and broadcast require a connected portal. This draft saves your preference only; no nearby workshop has been selected.'**
  String get message0430;

  /// No description provided for @message0431.
  ///
  /// In en_MY, this message translates to:
  /// **'No workshops with valid map locations match your filters. Workshops without coordinates can still be selected in List.'**
  String get message0431;

  /// No description provided for @message0432.
  ///
  /// In en_MY, this message translates to:
  /// **'When an ECU odometer is unavailable, CarCare estimates distance from fresh ECU speed readings while monitoring. Travel during a disconnection is not counted. Correct the estimate from your dashboard as needed.'**
  String get message0432;

  /// No description provided for @message0433.
  ///
  /// In en_MY, this message translates to:
  /// **'AI explanation of RPM'**
  String get message0433;

  /// No description provided for @message0434.
  ///
  /// In en_MY, this message translates to:
  /// **'This explains one stored engine-speed reading as a hypothetical snapshot. Its original timestamp is shown below. It does not describe the vehicle now; other recorded facts remain separate.'**
  String get message0434;

  /// No description provided for @message0435.
  ///
  /// In en_MY, this message translates to:
  /// **'A recorded RPM explanation has limited scope. Known faults and critical warnings use fixed guidance instead. Ask a qualified mechanic to assess a suspected fault.'**
  String get message0435;

  /// No description provided for @message0436.
  ///
  /// In en_MY, this message translates to:
  /// **'No intervals configured. Add engine oil, ATF oil, power steering fluid or inspections using your manufacturer’s recommended schedule.'**
  String get message0436;

  /// No description provided for @message0437.
  ///
  /// In en_MY, this message translates to:
  /// **'Use the manufacturer’s recommended schedule. Zero disables that threshold; at least one mileage or time threshold must be positive.'**
  String get message0437;

  /// No description provided for @message0438.
  ///
  /// In en_MY, this message translates to:
  /// **'Odometer estimates add distance from ECU speed while monitoring. Correct the reading from your dashboard whenever needed. Unmonitored travel is not counted.'**
  String get message0438;

  /// No description provided for @message0439.
  ///
  /// In en_MY, this message translates to:
  /// **'Enter the dashboard odometer to correct an estimate upwards or downwards. Future measured distance is added to the corrected reading.'**
  String get message0439;

  /// No description provided for @message0440.
  ///
  /// In en_MY, this message translates to:
  /// **'Enter the odometer shown on your dashboard. This replaces the app reading, including fractional distance, and recalculates mileage remaining for every maintenance item. Service history stays unchanged.'**
  String get message0440;

  /// No description provided for @message0441.
  ///
  /// In en_MY, this message translates to:
  /// **'OK'**
  String get message0441;

  /// No description provided for @message0442.
  ///
  /// In en_MY, this message translates to:
  /// **'Offline recorded RPM explanations · limited scope'**
  String get message0442;

  /// No description provided for @message0443.
  ///
  /// In en_MY, this message translates to:
  /// **'Real-time diagnostics'**
  String get message0443;

  /// No description provided for @message0444.
  ///
  /// In en_MY, this message translates to:
  /// **'Vehicle health'**
  String get message0444;

  /// No description provided for @message0445.
  ///
  /// In en_MY, this message translates to:
  /// **'Workshop name'**
  String get message0445;

  /// No description provided for @message0446.
  ///
  /// In en_MY, this message translates to:
  /// **'Service type'**
  String get message0446;

  /// No description provided for @message0447.
  ///
  /// In en_MY, this message translates to:
  /// **'Routine maintenance'**
  String get message0447;

  /// No description provided for @message0448.
  ///
  /// In en_MY, this message translates to:
  /// **'Notes'**
  String get message0448;

  /// No description provided for @message0449.
  ///
  /// In en_MY, this message translates to:
  /// **'Item name'**
  String get message0449;

  /// No description provided for @message0450.
  ///
  /// In en_MY, this message translates to:
  /// **'Interval (km)'**
  String get message0450;

  /// No description provided for @message0451.
  ///
  /// In en_MY, this message translates to:
  /// **'Interval (days)'**
  String get message0451;

  /// No description provided for @message0452.
  ///
  /// In en_MY, this message translates to:
  /// **'Last service mileage (km)'**
  String get message0452;

  /// No description provided for @message0453.
  ///
  /// In en_MY, this message translates to:
  /// **'Registration plate'**
  String get message0453;

  /// No description provided for @message0454.
  ///
  /// In en_MY, this message translates to:
  /// **'Manufacturer'**
  String get message0454;

  /// No description provided for @message0455.
  ///
  /// In en_MY, this message translates to:
  /// **'License plate'**
  String get message0455;

  /// No description provided for @message0456.
  ///
  /// In en_MY, this message translates to:
  /// **'ATF oil'**
  String get message0456;

  /// No description provided for @message0457.
  ///
  /// In en_MY, this message translates to:
  /// **'Power steering fluid'**
  String get message0457;

  /// No description provided for @message0458.
  ///
  /// In en_MY, this message translates to:
  /// **'Engine inspection'**
  String get message0458;

  /// No description provided for @message0459.
  ///
  /// In en_MY, this message translates to:
  /// **'Scheduled service'**
  String get message0459;

  /// No description provided for @message0460.
  ///
  /// In en_MY, this message translates to:
  /// **'Engine oil service'**
  String get message0460;

  /// No description provided for @message0461.
  ///
  /// In en_MY, this message translates to:
  /// **'Critical warning'**
  String get message0461;

  /// No description provided for @message0462.
  ///
  /// In en_MY, this message translates to:
  /// **'Clearing a DTC is not proof of repair.'**
  String get message0462;

  /// No description provided for @message0463.
  ///
  /// In en_MY, this message translates to:
  /// **'Loading model…'**
  String get message0463;

  /// No description provided for @message0464.
  ///
  /// In en_MY, this message translates to:
  /// **'Unloading model…'**
  String get message0464;

  /// No description provided for @message0465.
  ///
  /// In en_MY, this message translates to:
  /// **'Checking model status…'**
  String get message0465;

  /// No description provided for @message0466.
  ///
  /// In en_MY, this message translates to:
  /// **'Installing bundled model…'**
  String get message0466;

  /// No description provided for @message0467.
  ///
  /// In en_MY, this message translates to:
  /// **'Importing the verified GGUF…'**
  String get message0467;

  /// No description provided for @message0468.
  ///
  /// In en_MY, this message translates to:
  /// **'Deleting chat history…'**
  String get message0468;

  /// No description provided for @message0469.
  ///
  /// In en_MY, this message translates to:
  /// **'Chat history could not be deleted. Please retry.'**
  String get message0469;

  /// No description provided for @message0470.
  ///
  /// In en_MY, this message translates to:
  /// **'confirmed'**
  String get message0470;

  /// No description provided for @message0471.
  ///
  /// In en_MY, this message translates to:
  /// **'pending'**
  String get message0471;

  /// No description provided for @message0472.
  ///
  /// In en_MY, this message translates to:
  /// **'permanent'**
  String get message0472;

  /// No description provided for @message0473.
  ///
  /// In en_MY, this message translates to:
  /// **'unknown'**
  String get message0473;

  /// No description provided for @message0474.
  ///
  /// In en_MY, this message translates to:
  /// **'urgent'**
  String get message0474;

  /// No description provided for @message0475.
  ///
  /// In en_MY, this message translates to:
  /// **'inspection'**
  String get message0475;

  /// No description provided for @message0476.
  ///
  /// In en_MY, this message translates to:
  /// **'information'**
  String get message0476;

  /// No description provided for @message0477.
  ///
  /// In en_MY, this message translates to:
  /// **'Your account profile is saved online. Submitted appointments, their vehicle details and diagnostic snapshots are shared with recipient workshops. Unsent drafts remain on this device. GPS is shared only with consent. Workshop acceptance is required before assistance is confirmed. Remote maintenance resets require a separate integration.'**
  String get message0477;

  /// No description provided for @message0478.
  ///
  /// In en_MY, this message translates to:
  /// **'Accounts and records are local to this device. Recorded RPM explanations run offline on supported devices and do not provide a general health diagnosis. Email verification/recovery, workshop directory, remote service resets and dispatch require their respective integrations. Location is requested only after explicit consent in an emergency draft.'**
  String get message0478;

  /// No description provided for @message0479.
  ///
  /// In en_MY, this message translates to:
  /// **'Monitor the selected vehicle when CarCare is not visible.'**
  String get message0479;

  /// No description provided for @message0480.
  ///
  /// In en_MY, this message translates to:
  /// **'Enable background monitoring?'**
  String get message0480;

  /// No description provided for @message0481.
  ///
  /// In en_MY, this message translates to:
  /// **'Android will show a persistent notification while this selected scanner is monitored. It uses battery and can be stopped in the notification. Closing the task or force-stopping ends monitoring.'**
  String get message0481;

  /// No description provided for @message0482.
  ///
  /// In en_MY, this message translates to:
  /// **'An emergency request is already active for this vehicle.'**
  String get message0482;

  /// No description provided for @healthRpm.
  ///
  /// In en_MY, this message translates to:
  /// **'Recorded engine speed: {rpm} rpm.'**
  String healthRpm(String rpm);

  /// No description provided for @healthFuel.
  ///
  /// In en_MY, this message translates to:
  /// **'Recorded fuel level: {fuel}%.'**
  String healthFuel(String fuel);

  /// No description provided for @healthMileage.
  ///
  /// In en_MY, this message translates to:
  /// **'Recorded mileage: {mileage} km ({source}).'**
  String healthMileage(String mileage, String source);

  /// No description provided for @healthDtc.
  ///
  /// In en_MY, this message translates to:
  /// **'Recorded DTC {code}: {meaning}. Its current status is unknown.'**
  String healthDtc(String code, String meaning);

  /// No description provided for @healthInvestigate.
  ///
  /// In en_MY, this message translates to:
  /// **'A qualified mechanic should investigate the reported condition and identify its cause. A code alone does not identify a failed part.'**
  String get healthInvestigate;

  /// No description provided for @healthMissingRpm.
  ///
  /// In en_MY, this message translates to:
  /// **'Engine-speed data is unavailable or unsupported.'**
  String get healthMissingRpm;

  /// No description provided for @healthMissingFuel.
  ///
  /// In en_MY, this message translates to:
  /// **'Fuel-level data is unavailable or unsupported.'**
  String get healthMissingFuel;

  /// No description provided for @healthEstimated.
  ///
  /// In en_MY, this message translates to:
  /// **'estimated'**
  String get healthEstimated;

  /// No description provided for @healthManual.
  ///
  /// In en_MY, this message translates to:
  /// **'manual'**
  String get healthManual;

  /// No description provided for @healthShowOriginal.
  ///
  /// In en_MY, this message translates to:
  /// **'View original English analysis'**
  String get healthShowOriginal;

  /// No description provided for @healthTranslationUnavailable.
  ///
  /// In en_MY, this message translates to:
  /// **'Translation unavailable for this model output. The original English analysis is preserved.'**
  String get healthTranslationUnavailable;

  /// No description provided for @maintenanceTitle.
  ///
  /// In en_MY, this message translates to:
  /// **'{name}: {status}'**
  String maintenanceTitle(String name, String status);

  /// No description provided for @maintenanceDueBody.
  ///
  /// In en_MY, this message translates to:
  /// **'{plate}: service is due. Check your mileage and service date.'**
  String maintenanceDueBody(String plate);

  /// No description provided for @maintenanceSoonBody.
  ///
  /// In en_MY, this message translates to:
  /// **'{plate}: service is approaching. Check your mileage and service date.'**
  String maintenanceSoonBody(String plate);

  /// No description provided for @vehicleCount.
  ///
  /// In en_MY, this message translates to:
  /// **'{count} vehicles'**
  String vehicleCount(String count);

  /// No description provided for @helloUser.
  ///
  /// In en_MY, this message translates to:
  /// **'Hello, {name}'**
  String helloUser(String name);

  /// No description provided for @genericError.
  ///
  /// In en_MY, this message translates to:
  /// **'Something went wrong. Please try again.'**
  String get genericError;

  /// No description provided for @invalidCredentials.
  ///
  /// In en_MY, this message translates to:
  /// **'Email or password is incorrect.'**
  String get invalidCredentials;

  /// No description provided for @emailUnverified.
  ///
  /// In en_MY, this message translates to:
  /// **'Verify your email before signing in.'**
  String get emailUnverified;

  /// No description provided for @sessionExpired.
  ///
  /// In en_MY, this message translates to:
  /// **'Your session has expired. Please sign in again.'**
  String get sessionExpired;

  /// No description provided for @rateLimited.
  ///
  /// In en_MY, this message translates to:
  /// **'Too many attempts. Please try again later.'**
  String get rateLimited;
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(lookupAppLocalizations(locale));
  }

  @override
  bool isSupported(Locale locale) =>
      <String>['en', 'ms'].contains(locale.languageCode);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

AppLocalizations lookupAppLocalizations(Locale locale) {
  // Lookup logic when language+country codes are specified.
  switch (locale.languageCode) {
    case 'en':
      {
        switch (locale.countryCode) {
          case 'MY':
            return AppLocalizationsEnMy();
        }
        break;
      }
    case 'ms':
      {
        switch (locale.countryCode) {
          case 'MY':
            return AppLocalizationsMsMy();
        }
        break;
      }
  }

  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'en':
      return AppLocalizationsEn();
    case 'ms':
      return AppLocalizationsMs();
  }

  throw FlutterError(
    'AppLocalizations.delegate failed to load unsupported locale "$locale". This is likely '
    'an issue with the localizations generation tool. Please file an issue '
    'on GitHub with a reproducible sample app and the gen-l10n configuration '
    'that was used.',
  );
}
