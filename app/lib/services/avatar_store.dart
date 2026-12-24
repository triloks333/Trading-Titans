import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Profile photos by user id, for every avatar in the app.
///
/// Leaderboards, chat and profiles only need to know a user's id. Ids asked for
/// in the same frame are looked up together through `user_avatars()`. A failed
/// lookup leaves everyone on their initial: a missing photo must never break the
/// screen it sits on.
///
/// A photo is remembered for [_fresh], but "no photo" only for [_retry], because
/// people add one while their friends have a chat open. While any avatar is on
/// screen, listeners are nudged every [_nudge] so those answers are asked again.
class AvatarStore extends ChangeNotifier {
  AvatarStore({
    Future<Map<String, String>> Function(List<String> ids)? loader,
    String Function(String path)? urlOf,
    DateTime Function()? now,
  })  : _loader = loader ?? _fromServer,
        _urlOf = urlOf ?? _publicUrl,
        _now = now ?? DateTime.now;

  static AvatarStore instance = AvatarStore();

  static const bucket = 'avatars';
  static const _fresh = Duration(minutes: 10);
  static const _retry = Duration(minutes: 1);
  static const _nudge = Duration(seconds: 30);
  static final _uuid = RegExp(r'^[0-9a-fA-F-]{36}$');

  final Future<Map<String, String>> Function(List<String> ids) _loader;
  final String Function(String path) _urlOf;
  final DateTime Function() _now;

  final Map<String, String?> _paths = {};
  final Map<String, DateTime> _expires = {};
  final Set<String> _wanted = {};

  /// People whose photo would not load, and how often it has been retried.
  final Set<String> _broken = {};
  final Map<String, int> _retries = {};

  Timer? _recheck;

  @override
  void addListener(VoidCallback listener) {
    super.addListener(listener);
    _recheck ??= Timer.periodic(_nudge, (_) => notifyListeners());
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (!hasListeners) {
      _recheck?.cancel();
      _recheck = null;
    }
  }

  @override
  void dispose() {
    _recheck?.cancel();
    super.dispose();
  }

  /// The photo's address, or null when there is none or it isn't known yet.
  /// Listeners are told when that changes.
  String? urlFor(String? userId) {
    if (userId == null || !_uuid.hasMatch(userId)) return null;
    final until = _expires[userId];
    if (until == null || until.isBefore(_now())) {
      // Set at once, so a rebuild before the answer doesn't ask again.
      _expires[userId] = _now().add(_retry);
      if (_wanted.isEmpty) scheduleMicrotask(_flush);
      _wanted.add(userId);
    }
    final path = _paths[userId];
    return path == null ? null : _urlOf(path);
  }

  /// Records a photo we already know, such as one just uploaded or removed.
  void put(String userId, String? path) {
    _expires[userId] = _now().add(_fresh);
    if (_paths[userId] == path && _paths.containsKey(userId)) return;
    _paths[userId] = path;
    notifyListeners();
  }

  /// Goes up each time a photo that failed should be fetched afresh; an image
  /// widget keyed by it starts over.
  int retriesFor(String? userId) => _retries[userId] ?? 0;

  /// The file behind [url] would not load: a bad connection, or the member changed
  /// their photo, which deletes the old file. Asks again after [_retry].
  void failed(String userId, String url) {
    final path = _paths[userId];
    if (path == null || _urlOf(path) != url) return;
    _broken.add(userId);
    final soon = _now().add(_retry);
    if (_expires[userId]?.isAfter(soon) ?? true) _expires[userId] = soon;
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
          if (_broken.remove(id) && found[id] != null) {
            _retries[id] = retriesFor(id) + 1;
            changed = true;
          }
          _paths[id] = found[id];
          _expires[id] = _now().add(found[id] == null ? _retry : _fresh);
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
