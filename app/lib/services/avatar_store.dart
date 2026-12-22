import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Profile photos by user id, for every avatar in the app.
///
/// Leaderboards, chat and profiles only need to know a user's id. Ids asked for
/// in the same frame are looked up together through `user_avatars()`, and answers
/// are kept for [_fresh]. A failed lookup leaves everyone on their initial: a
/// missing photo must never break the screen it sits on.
class AvatarStore extends ChangeNotifier {
  AvatarStore({Future<Map<String, String>> Function(List<String> ids)? loader, String Function(String path)? urlOf})
      : _loader = loader ?? _fromServer,
        _urlOf = urlOf ?? _publicUrl;

  static AvatarStore instance = AvatarStore();

  static const bucket = 'avatars';
  static const _fresh = Duration(minutes: 10);
  static const _retry = Duration(minutes: 1);
  static final _uuid = RegExp(r'^[0-9a-fA-F-]{36}$');

  final Future<Map<String, String>> Function(List<String> ids) _loader;
  final String Function(String path) _urlOf;

  final Map<String, String?> _paths = {};
  final Map<String, DateTime> _expires = {};
  final Set<String> _wanted = {};

  /// The photo's address, or null when there is none or it isn't known yet.
  /// Listeners are told when that changes.
  String? urlFor(String? userId) {
    if (userId == null || !_uuid.hasMatch(userId)) return null;
    final until = _expires[userId];
    if (until == null || until.isBefore(DateTime.now())) {
      // Set at once, so a rebuild before the answer doesn't ask again.
      _expires[userId] = DateTime.now().add(_retry);
      if (_wanted.isEmpty) scheduleMicrotask(_flush);
      _wanted.add(userId);
    }
    final path = _paths[userId];
    return path == null ? null : _urlOf(path);
  }

  /// Records a photo we already know, such as one just uploaded or removed.
  void put(String userId, String? path) {
    _expires[userId] = DateTime.now().add(_fresh);
    if (_paths[userId] == path && _paths.containsKey(userId)) return;
    _paths[userId] = path;
    notifyListeners();
  }

  Future<void> _flush() async {
    final ids = _wanted.toList();
    _wanted.clear();
    // user_avatars() answers for up to 500 people at a time.
    for (var i = 0; i < ids.length; i += 500) {
      final batch = ids.sublist(i, i + 500 > ids.length ? ids.length : i + 500);
      try {
        final found = await _loader(batch);
        var changed = false;
        for (final id in batch) {
          changed |= _paths[id] != found[id];
          _paths[id] = found[id];
          _expires[id] = DateTime.now().add(_fresh);
        }
        if (changed) notifyListeners();
      } catch (e) {
        debugPrint('AvatarStore: photo lookup failed, showing initials: $e');
      }
    }
  }

  static Future<Map<String, String>> _fromServer(List<String> ids) async {
    final rows = await Supabase.instance.client.rpc('user_avatars', params: {'p_ids': ids});
    return {
      for (final r in rows as List<dynamic>)
        if ((r as Map)['avatar_path'] != null) '${r['user_id']}': '${r['avatar_path']}',
    };
  }

  static String _publicUrl(String path) => Supabase.instance.client.storage.from(bucket).getPublicUrl(path);
}
