import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../theme/neu_colors.dart';
import 'timeline/timeline_bubble_frame.dart'
    show
        AttachmentBubbleIcon,
        attachmentBubbleDecoration,
        outgoingBubbleForeground;

typedef LocationUriLauncher = Future<bool> Function(Uri uri);

({double latitude, double longitude})? _parseGeoPoint(String value) {
  if (!value.toLowerCase().startsWith('geo:')) return null;
  final payload = value.substring(4).split(RegExp(r'[;?]')).first;
  final parts = payload.split(',');
  if (parts.length < 2 || parts.length > 3) return null;
  final decimal = RegExp(r'^[+-]?(?:\d+(?:\.\d*)?|\.\d+)$');
  if (parts.any((part) => !decimal.hasMatch(part))) return null;
  final latitude = double.tryParse(parts[0]);
  final longitude = double.tryParse(parts[1]);
  final altitude = parts.length == 3 ? double.tryParse(parts[2]) : null;
  if (latitude == null ||
      longitude == null ||
      !latitude.isFinite ||
      !longitude.isFinite ||
      (parts.length == 3 && (altitude == null || !altitude.isFinite)) ||
      latitude.abs() > 90 ||
      longitude.abs() > 180) {
    return null;
  }
  return (latitude: latitude, longitude: longitude);
}

/// Renders a received `m.location` and opens it in a maps application.
class LocationMessageBubble extends StatelessWidget {
  final String body;
  final String geoUri;
  final bool isMe;
  final Widget metadata;
  final Widget? reactions;
  final double maxWidth;
  final BorderRadius? borderRadius;
  final LocationUriLauncher? launchUri;

  const LocationMessageBubble({
    super.key,
    required this.body,
    required this.geoUri,
    required this.isMe,
    required this.metadata,
    this.reactions,
    this.maxWidth = 240,
    this.borderRadius,
    this.launchUri,
  });

  Future<void> _open(BuildContext context) async {
    final point = _parseGeoPoint(geoUri);
    if (point == null) {
      _showError(context, '位置链接无效');
      return;
    }
    final launcher =
        launchUri ??
        (uri) => launchUrl(uri, mode: LaunchMode.externalApplication);
    try {
      if (await launcher(Uri.parse(geoUri))) return;
    } catch (_) {
      // Browsers commonly reject geo: even though an HTTPS map works.
    }
    final fallback = Uri(
      scheme: 'https',
      host: 'www.openstreetmap.org',
      path: '/',
      queryParameters: {
        'mlat': point.latitude.toString(),
        'mlon': point.longitude.toString(),
      },
      fragment: 'map=16/${point.latitude}/${point.longitude}',
    );
    try {
      if (await launcher(fallback)) return;
      if (context.mounted) _showError(context, '无法打开地图');
    } catch (_) {
      if (context.mounted) _showError(context, '无法打开地图');
    }
  }

  void _showError(BuildContext context, String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 2)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.neu;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final foreground = isMe
        ? outgoingBubbleForeground(context)
        : context.isMaterial
        ? scheme.onSurface
        : colors.text;
    final trailing = context.isMaterial
        ? (isMe ? foreground : scheme.onSurfaceVariant)
        : (isMe ? foreground.withValues(alpha: 0.7) : colors.textTertiary);
    final label = body.trim().isEmpty ? geoUri : body;
    final decoration = attachmentBubbleDecoration(
      context,
      isMe: isMe,
      borderRadius: borderRadius,
    );
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: Container(
        decoration: decoration,
        child: ClipPath.shape(
          shape: decoration.shape,
          child: Stack(
            children: [
              Material(
                type: MaterialType.transparency,
                child: InkWell(
                  onTap: () => _open(context),
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      12,
                      12,
                      12,
                      reactions != null ? 26 : 22,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            AttachmentBubbleIcon(
                              icon: Icons.location_on_rounded,
                              isMe: isMe,
                              location: true,
                            ),
                            const SizedBox(width: 10),
                            Flexible(
                              child: Text(
                                label,
                                style:
                                    (context.isMaterial
                                            ? theme.textTheme.titleSmall
                                            : theme.textTheme.bodyMedium)
                                        ?.copyWith(color: foreground),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Icon(
                              Icons.open_in_new_rounded,
                              size: 18,
                              color: trailing,
                            ),
                          ],
                        ),
                        if (reactions != null) ...[
                          const SizedBox(height: 8),
                          reactions!,
                        ],
                      ],
                    ),
                  ),
                ),
              ),
              metadata,
            ],
          ),
        ),
      ),
    );
  }
}
