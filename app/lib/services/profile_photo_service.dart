import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'avatar_store.dart';

/// Sets and removes the signed-in member's own profile photo.
///
/// Who may have one, how often it can change and what counts as a valid file are
/// all decided by `set_my_avatar()` and the storage rules; this shows their answer.
class ProfilePhotoService {
  ProfilePhotoService._();

  static SupabaseClient get _db => Supabase.instance.client;

  /// Uploads [jpeg] and makes it the profile photo. Returns null on success, or
  /// a sentence to show the member.
  static Future<String?> save(Uint8List jpeg) async {
    final uid = _db.auth.currentUser?.id;
    if (uid == null) return 'Sign in to add a photo.';
    final files = _db.storage.from(AvatarStore.bucket);
    // A new name each time, so nobody keeps seeing an old cached photo.
    final path = '$uid/${DateTime.now().millisecondsSinceEpoch}.jpg';
    try {
      await files.uploadBinary(path, jpeg,
          fileOptions: const FileOptions(contentType: 'image/jpeg', cacheControl: '31536000'));
      await _db.rpc('set_my_avatar', params: {'p_path': path});
    } catch (e) {
      debugPrint('ProfilePhotoService.save failed: $e');
      await _deleteAllExcept(uid, null, only: path);
      return readableFailure(e);
    }
    AvatarStore.instance.put(uid, path);
    await _deleteAllExcept(uid, path);
    return null;
  }

  /// Goes back to the initial. Returns null on success, or what to tell the member.
  static Future<String?> remove() async {
    final uid = _db.auth.currentUser?.id;
    if (uid == null) return 'Sign in first.';
    try {
      await _db.rpc('set_my_avatar', params: {'p_path': null});
    } catch (e) {
      debugPrint('ProfilePhotoService.remove failed: $e');
      return readableFailure(e);
    }
    AvatarStore.instance.put(uid, null);
    await _deleteAllExcept(uid, null);
    return null;
  }

  /// Deletes the member's stored photos before their account goes. Never throws,
  /// so it can't stand in the way of deleting the account.
  static Future<void> deleteFiles() async {
    final uid = _db.auth.currentUser?.id;
    if (uid != null) await _deleteAllExcept(uid, null);
  }

  /// Tidies the member's folder. A leftover file is harmless, so failures are only logged.
  static Future<void> _deleteAllExcept(String uid, String? keep, {String? only}) async {
    try {
      final files = _db.storage.from(AvatarStore.bucket);
      final paths = only != null
          ? [only]
          : [
              for (final f in await files.list(path: uid))
                if ('$uid/${f.name}' != keep) '$uid/${f.name}',
            ];
      if (paths.isNotEmpty) await files.remove(paths);
    } catch (e) {
      debugPrint('ProfilePhotoService: could not tidy old photos: $e');
    }
  }

  /// `set_my_avatar()` starts messages meant for members with 'avatar: '.
  /// Anything else gets general wording, so no internal detail reaches the screen.
  @visibleForTesting
  static String readableFailure(Object error) {
    final raw = error is PostgrestException ? error.message : '$error';
    final at = raw.indexOf('avatar: ');
    if (at != -1) {
      final message = raw.substring(at + 'avatar: '.length).trim();
      if (message.isNotEmpty) return '${message[0].toUpperCase()}${message.substring(1)}.';
    }
    return "Your photo couldn't be saved. Check your connection and try again.";
  }
}
