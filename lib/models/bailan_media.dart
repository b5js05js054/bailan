/// The media origin used by the Bailan relay deployment.
final Uri bailanMediaOrigin = Uri.parse(
  const String.fromEnvironment(
    'BAILAN_ORIGIN',
    defaultValue: 'http://devin.tkaw.cloud',
  ),
);

final _mediaPath = RegExp(
  r'^/v1/media/files/[a-f0-9]{24}\.(?:png|jpg|webp|mp4)$',
  caseSensitive: false,
);
final _signature = RegExp(r'^[a-f0-9]{64}$', caseSensitive: false);

/// Parses a signed relay media URL that this client is allowed to load.
///
/// The relay signs the complete file name and expiry because media elements
/// cannot attach the account authorization header. Only the configured relay
/// origin, its media route, and the extensions served by the relay are
/// accepted here; ordinary remote URLs remain links in chat Markdown.
Uri? bailanMediaUri(String value) {
  final uri = Uri.tryParse(value.trim());
  if (uri == null || !_sameOrigin(uri, bailanMediaOrigin)) return null;
  if (!_mediaPath.hasMatch(uri.path) || uri.fragment.isNotEmpty) return null;
  final parameters = uri.queryParametersAll;
  if (parameters.length != 2 ||
      parameters['exp']?.length != 1 ||
      parameters['sig']?.length != 1) {
    return null;
  }
  final expiry = int.tryParse(parameters['exp']!.single);
  final signature = parameters['sig']!.single;
  if (expiry == null || expiry <= 0 || !_signature.hasMatch(signature)) {
    return null;
  }
  return uri;
}

/// Whether [uri] points to a relay image returned by the media service.
bool bailanImageUri(Uri uri) =>
    uri.path.toLowerCase().endsWith('.png') ||
    uri.path.toLowerCase().endsWith('.jpg') ||
    uri.path.toLowerCase().endsWith('.webp');

/// Whether [uri] points to a relay video returned by the media service.
bool bailanVideoUri(Uri uri) => uri.path.toLowerCase().endsWith('.mp4');

bool _sameOrigin(Uri value, Uri origin) =>
    value.scheme == origin.scheme &&
    value.host == origin.host &&
    value.port == origin.port &&
    value.userInfo.isEmpty;
