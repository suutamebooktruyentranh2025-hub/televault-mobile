/// Supabase + OAuth redirect (cùng project với crawler).
final class AppConfig {
  AppConfig._();

  /// Same whitelist form as crawler / crawler_mobile.
  static final Uri whitelistRegisterFormUri =
      Uri.parse('https://forms.gle/nyy47Fi5FQESaHyU7');

  static const int freeUserTokenMax = 100;

  static const String oauthRedirectUrl = 'com.televault.televault://oauth2callback';
  static const String oauthRedirectScheme = 'com.televault.televault';
  static const String oauthRedirectHost = 'oauth2callback';

}
