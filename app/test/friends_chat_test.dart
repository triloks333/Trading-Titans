// Friends, Friends chat and @friends against a stubbed backend.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mobile/core/theme.dart';
import 'package:mobile/screens/main/chat_screen.dart';
import 'package:mobile/screens/main/compete_screen.dart';
import 'package:mobile/screens/main/friends_chat_view.dart';
import 'package:mobile/screens/main/friends_screen.dart';
import 'package:mobile/screens/main/notifications_screen.dart';
import 'package:mobile/screens/main/profile_screen.dart';
import 'package:mobile/services/app_flags_service.dart';
import 'package:mobile/services/auth_service.dart';
import 'package:mobile/services/chat_service.dart';
import 'package:mobile/services/currency_service.dart';
import 'package:mobile/services/friend_chat_service.dart';
import 'package:mobile/services/notification_service.dart';
import 'package:mobile/services/plan_service.dart';
import 'package:mobile/services/theme_service.dart';
import 'package:mobile/widgets/swipe_to_reply.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

Map<String, dynamic> _message(String id, String author, String? body, [Map<String, dynamic> extra = const {}]) => {
      'id': id,
      'user_id': 'user-$author',
      'kind': 'text',
      'body': body,
      'created_at': '2026-12-20T10:0${id.substring(1)}:00Z',
      'is_deleted': false,
      'author_name': author,
      'author_tier': 'free',
      'reactions': [],
      'read_count': 0,
      'friend_count': 2,
      ...extra,
    };

Map<String, dynamic> _person(String kind, String name, {bool admin = false}) =>
    {'kind': kind, 'user_id': 'user-$name', 'name': name, 'tier': 'free', 'is_admin': admin};

final _feed = [
  _message('m4', 'Ravi', 'why?', {
    'reply_to_id': 'm1',
    'reply_author_name': 'Asha',
    'reply_body': 'bought nifty',
    'reply_kind': 'text',
  }),
  _message('m3', 'Asha', null, {'is_deleted': true}),
  _message('m2', 'Ravi', 'who said that', {'reply_to_id': 'gone'}),
  _message('m1', 'Asha', 'hello friends', {
    'reactions': [
      {'user_id': 'user-Ravi', 'name': 'Ravi', 'emoji': '🔥'},
      {'user_id': 'user-Meera', 'name': 'Meera', 'emoji': '🔥'},
    ],
  }),
];

void main() {
  final calls = <(String, Map<String, dynamic>)>[];
  var hasFriends = true;
  String? refusal;

  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'http://127.0.0.1:9',
      anonKey: 'friends-test-key',
      httpClient: MockClient((req) async {
        final fn = req.url.pathSegments.last;
        final raw = req.body.isEmpty ? null : jsonDecode(req.body);
        final args = raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
        calls.add((fn, args));
        http.Response json(Object? body, [int code = 200]) => http.Response.bytes(utf8.encode(jsonEncode(body)), code,
            request: req, headers: {'content-type': 'application/json; charset=utf-8'});
        if (fn == 'send_friend_message' && refusal != null) {
          return json({'message': refusal, 'code': 'P0001'}, 400);
        }
        return json(switch (fn) {
          'friend_feed' when args['p_id'] != null => [_message('m9', 'Me', 'on my way')],
          'friend_feed' => hasFriends ? _feed : [],
          'friend_chat_summary' => [
              {'friends': hasFriends ? 2 : 0, 'unread': 0, 'requests': 1, 'muted_until': null},
            ],
          'my_friend_lists' => hasFriends
              ? [
                  _person('friend', 'Asha'),
                  _person('friend', 'Ravi', admin: true),
                  _person('incoming', 'Meera'),
                  _person('blocked', 'Rude'),
                ]
              : [],
          'send_friend_message' => 'm9',
          'respond_friend_request' => 'friends',
          'chat_feed' => [
              _message('m3', 'Rude', 'buy my course'),
              _message('m2', 'Ravi', 'look at this @friends'),
              _message('m1', 'Asha', 'hello room'),
            ],
          _ => [],
        });
      }),
    );
  });

  setUp(() {
    calls.clear();
    hasFriends = true;
    refusal = null;
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  Future<void> show(WidgetTester tester, Widget home, {bool wideFontOk = false}) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final previous = FlutterError.onError;
    addTearDown(() => FlutterError.onError = previous);
    FlutterError.onError = (d) {
      final m = '${d.exception}';
      if (m.contains('google_fonts') || wideFontOk && m.contains('overflowed')) return;
      previous?.call(d);
    };
    await tester.pumpWidget(ChangeNotifierProvider(
      create: (_) => AuthService(),
      child: MaterialApp(theme: AppTheme.darkTheme, home: home),
    ));
    await settle(tester);
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
  }

  group('wording and models', () {
    test('typing names one or two friends, then counts', () {
      expect(typingLabel([]), '');
      expect(typingLabel(['Asha']), 'Asha is typing…');
      expect(typingLabel(['Asha', 'Ravi']), 'Asha and Ravi are typing…');
      expect(typingLabel(['Asha', 'Ravi', 'Meera']), '3 friends are typing…');
    });

    test('reactions are grouped, most used first', () {
      FriendReaction r(String e) => FriendReaction(userId: e, name: 'x', emoji: e);
      expect(reactionCounts([r('👍'), r('🔥'), r('🔥')]), [('🔥', 2), ('👍', 1)]);
    });

    test('ticks follow how many friends have read it', () {
      ReadState of(int read) => FriendMessage.fromRow(_message('m1', 'Me', 'x', {'read_count': read})).readState;
      expect([of(0), of(1), of(2)], [ReadState.sent, ReadState.readBySome, ReadState.readByAll]);
    });

    test('a quote from someone who is not my friend says it cannot be seen', () {
      expect(FriendMessage.fromRow(_message('m1', 'Ravi', 'x', {'reply_to_id': 'q'})).replySnippet,
          'You can\'t see this message');
    });
  });

  group('alerts', () {
    test('friends chat is told from the room by its tag', () {
      expect(NotificationService.isFriendsChat({'type': 'chat', 'tag': 'friends_chat'}), isTrue);
      expect(NotificationService.isFriendsChat(jsonEncode({'type': 'friends_chat', 'tag': 'friends_chat'})), isTrue);
      expect(NotificationService.isFriendsChat({'type': 'chat', 'tag': '@friends'}), isFalse);
      expect(NotificationService.isFriendsChat(null), isFalse);
    });

    test('both new routes can be opened', () {
      expect(kNotificationCtaRoutes, containsAll(['friends', 'friends_chat']));
    });
  });

  testWidgets('friends chat shows quotes, deleted messages and reactions', (tester) async {
    await show(tester, const Scaffold(body: FriendsChatView()));
    expect(find.text('hello friends', findRichText: true), findsOneWidget);
    expect(find.text('bought nifty'), findsOneWidget);
    expect(find.text('You can\'t see this message'), findsOneWidget);
    expect(find.textContaining('deleted', findRichText: true), findsOneWidget);
    expect(find.textContaining('🔥'), findsWidgets);
    expect(FriendChatService.isOpen, isTrue);
    await close(tester);
    expect(FriendChatService.isOpen, isFalse);
  });

  testWidgets('dragging a message right and letting go replies to it', (tester) async {
    await show(tester, const Scaffold(body: FriendsChatView()));
    await tester.drag(find.text('hello friends', findRichText: true), const Offset(120, 0));
    await settle(tester);
    expect(find.byTooltip('Cancel reply'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'on my way');
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await settle(tester);
    final sent = calls.where((c) => c.$1 == 'send_friend_message').single.$2;
    expect(sent['p_body'], 'on my way');
    expect(sent['p_reply_to'], 'm1');
    expect(find.text('on my way', findRichText: true), findsOneWidget);
    expect(find.byTooltip('Cancel reply'), findsNothing);
    await close(tester);
  });

  testWidgets('a short drag, or one to the left, does not reply', (tester) async {
    var replies = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SwipeToReply(onReply: () => replies++, child: const SizedBox(width: 300, height: 60, child: Text('hi'))),
      ),
    ));
    await tester.drag(find.text('hi'), const Offset(45, 0));
    await tester.pumpAndSettle();
    await tester.drag(find.text('hi'), const Offset(-150, 0));
    await tester.pumpAndSettle();
    expect(replies, 0);
  });

  testWidgets('a message the server refuses stays, with the reason', (tester) async {
    refusal = 'friends: You are sending messages too fast';
    await show(tester, const Scaffold(body: FriendsChatView()));
    await tester.enterText(find.byType(TextField), 'spam');
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await settle(tester);
    expect(find.text('spam', findRichText: true), findsOneWidget);
    await tester.tap(find.text('spam', findRichText: true));
    await settle(tester);
    expect(find.textContaining('You are sending messages too fast'), findsOneWidget);
    await close(tester);
  });

  testWidgets('with no friends the chat offers to add some', (tester) async {
    hasFriends = false;
    await show(tester, const Scaffold(body: FriendsChatView()));
    expect(find.textContaining('Add friends', findRichText: true), findsWidgets);
    await close(tester);
  });

  testWidgets('the Friends screen lists requests, and accepts one', (tester) async {
    await show(tester, const FriendsScreen());
    expect(find.text('Friend requests · 1'), findsOneWidget);
    expect(find.text('Your friends · 2'), findsOneWidget);
    expect(find.text('Blocked · 1'), findsOneWidget);
    await tester.tap(find.text('Accept'));
    await settle(tester);
    expect(calls.where((c) => c.$1 == 'respond_friend_request').single.$2, {'p_user': 'user-Meera', 'p_accept': true});
    await close(tester);
  });

  testWidgets('the room hides people I blocked and highlights @friends from a friend', (tester) async {
    await show(tester, const ChatScreen());
    await settle(tester);
    expect(find.text('hello room', findRichText: true), findsOneWidget);
    expect(find.text('buy my course', findRichText: true), findsNothing);
    expect(find.text('TAGGED FRIENDS'), findsOneWidget);
    await close(tester);
  });

  testWidgets('everyone is offered @friends in the room', (tester) async {
    await show(tester, const ChatScreen());
    await tester.enterText(find.byType(TextField).first, '@fr');
    await tester.pump();
    await tester.tap(find.widgetWithText(ListTile, '@friends'));
    await tester.pump();
    expect(find.text('@friends '), findsOneWidget);
    await close(tester);
  });

  testWidgets('room alerts are only held back while the Room tab shows', (tester) async {
    await show(tester, const ChatScreen());
    expect(ChatService.isChatRoomActive, isTrue);
    expect(find.text('Tickets'), findsNothing);
    await tester.tap(find.text('Friends'));
    await settle(tester);
    expect(ChatService.isChatRoomActive, isFalse);
    expect(FriendChatService.isOpen, isTrue);
    expect(find.text('hello friends', findRichText: true), findsOneWidget);
    await tester.tap(find.text('Room'));
    await settle(tester);
    expect(ChatService.isChatRoomActive, isTrue);
    expect(FriendChatService.isOpen, isFalse);
    await close(tester);
  });

  testWidgets('Profile shows Friends above every group, with waiting requests', (tester) async {
    await show(
      tester,
      MultiProvider(providers: [
        ChangeNotifierProvider.value(value: ThemeService()),
        ChangeNotifierProvider.value(value: AppFlagsService.instance),
        ChangeNotifierProvider.value(value: CurrencyService.instance),
        ChangeNotifierProvider.value(value: PlanService.instance),
      ], child: const ProfileScreen()),
    );
    expect(find.text('1 friend request waiting'), findsOneWidget);
    expect(tester.getTopLeft(find.text('Friends')).dy, lessThan(tester.getTopLeft(find.text('ACCOUNT')).dy));
    await close(tester);
  });

  // The test font is about twice as wide as ours, too wide for this tab's switch.
  testWidgets('the friends board offers to add friends', (tester) async {
    await show(tester, CompeteScreen(initialView: CompeteView.league, loader: (_) async => []), wideFontOk: true);
    await tester.tap(find.text('Friends'));
    await settle(tester);
    expect(find.text('Add or manage friends'), findsOneWidget);
    expect(find.textContaining('people you referred'), findsNothing);
    await close(tester);
  });
}
