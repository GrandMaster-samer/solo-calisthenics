/// Rules for the credit shown with an exercise clip: the name of the person in
/// it and a link to their public profile. Used for the bundled seed data (checked
/// by tests) and, later, for community submissions, so both follow one rule set.
abstract final class CreditRules {
  static const maxNameLength = 40;
  static const maxUrlLength = 200;

  /// Profile links may only point to these sites, over https.
  static const allowedHosts = {
    'instagram.com',
    'www.instagram.com',
    'tiktok.com',
    'www.tiktok.com',
    'youtube.com',
    'www.youtube.com',
    'm.youtube.com',
    'youtu.be',
    'x.com',
    'twitter.com',
    'facebook.com',
    'www.facebook.com',
    'm.facebook.com',
  };

  // Letters and marks of any script (Arabic included), digits, space and . _ - ' @
  // Everything else is refused, including control and bidi-override characters
  // that could make a name display differently from what it is.
  static final _name = RegExp(r"^[\p{L}\p{M}\p{N} ._'@-]+$", unicode: true);
  static final _hasLetterOrDigit = RegExp(r'[\p{L}\p{N}]', unicode: true);

  /// Whether [name] can be shown as a credit.
  static bool isValidName(String? name) {
    if (name == null) return false;
    if (name.isEmpty || name.length > maxNameLength) return false;
    if (name.trim() != name || name.contains('  ')) return false;
    return _name.hasMatch(name) && _hasLetterOrDigit.hasMatch(name);
  }

  /// The profile link as a [Uri] when it is safe to open, otherwise null.
  static Uri? safeProfileUrl(String? url) {
    if (url == null || url.isEmpty || url.length > maxUrlLength) return null;
    final uri = Uri.tryParse(url);
    if (uri == null || uri.scheme != 'https' || !uri.hasAuthority) return null;
    if (uri.userInfo.isNotEmpty || (uri.hasPort && uri.port != 443)) {
      return null;
    }
    if (!allowedHosts.contains(uri.host.toLowerCase())) return null;
    return uri;
  }
}
