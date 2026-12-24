import 'package:flutter/material.dart';

import '../core/theme.dart';
import '../services/avatar_store.dart';

/// The letter shown when someone has no photo. Names are user input, so blank,
/// whitespace-only and multi-code-unit names must not throw (that would blank the
/// whole list they sit in).
String avatarInitial(String? name) {
  final trimmed = (name ?? '').trim();
  if (trimmed.isEmpty) return '?';
  return trimmed.characters.first.toUpperCase();
}

/// Someone's profile photo in a circle, or their initial until there is one.
///
/// Give it the [userId] and [name]; it finds the photo itself through
/// [AvatarStore], so lists and queries don't need to carry it.
///
/// ```dart
/// TitanAvatar(userId: m.userId, name: m.authorName, size: 28,
///     onTap: () => openUserProfile(context, m.userId))
/// ```
class TitanAvatar extends StatelessWidget {
  const TitanAvatar({
    super.key,
    required this.userId,
    required this.name,
    this.size = 36,
    this.fill,
    this.textColor,
    this.ring,
    this.ringWidth = 2,
    this.onTap,
    this.store,
  });

  final String? userId;
  final String? name;

  /// Width and height, ring included.
  final double size;

  /// Behind the initial. Defaults to the secondary surface colour.
  final Color? fill;
  final Color? textColor;

  /// An outline, such as gold for first place.
  final Color? ring;
  final double ringWidth;
  final VoidCallback? onTap;

  /// Replaces [AvatarStore.instance] (tests).
  final AvatarStore? store;

  @override
  Widget build(BuildContext context) {
    final photos = store ?? AvatarStore.instance;
    final initial = Center(
      child: Text(
        avatarInitial(name),
        textScaler: TextScaler.noScaling,
        style: AppFonts.sans(size: size * 0.38, weight: FontWeight.w600, color: textColor ?? AppColors.ink3),
      ),
    );
    final circle = Container(
      width: size,
      height: size,
      clipBehavior: Clip.antiAlias,
      foregroundDecoration:
          ring == null ? null : BoxDecoration(shape: BoxShape.circle, border: Border.all(color: ring!, width: ringWidth)),
      decoration: BoxDecoration(color: fill ?? AppColors.cream, shape: BoxShape.circle),
      child: ListenableBuilder(
        listenable: photos,
        builder: (context, _) {
          final url = photos.urlFor(userId);
          if (url == null) return initial;
          return Image.network(
            url,
            // A new key makes a photo that failed to load try again.
            key: ValueKey((url, photos.retriesFor(userId))),
            width: size,
            height: size,
            fit: BoxFit.cover,
            cacheWidth: (size * MediaQuery.devicePixelRatioOf(context)).ceil(),
            gaplessPlayback: true,
            excludeFromSemantics: true,
            // The initial holds the space until the photo is ready, and stays if it fails.
            frameBuilder: (_, child, frame, sync) => sync || frame != null ? child : initial,
            errorBuilder: (_, _, _) {
              photos.failed(userId!, url);
              return initial;
            },
          );
        },
      ),
    );
    if (onTap == null) return ExcludeSemantics(child: circle);
    final who = (name ?? '').trim();
    return Semantics(
      button: true,
      label: who.isEmpty ? 'Open profile' : 'Open $who\'s profile',
      excludeSemantics: true,
      child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: onTap, child: circle),
    );
  }
}
