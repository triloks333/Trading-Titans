import 'package:package_info_plus/package_info_plus.dart';
import 'package:pub_semver/pub_semver.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// One release as the What's New screen shows it after an update.
class WhatsNewRelease {
  const WhatsNewRelease({
    required this.version,
    required this.date,
    required this.headline,
    required this.summary,
    this.image,
    this.clip,
    this.improved = const [],
    this.fixed = const [],
  });

  /// `x.y.z`, as in pubspec.yaml without the build number.
  final String version;
  final String date;
  final String headline;
  final String summary;

  /// Optional 16:9 picture in `assets/whats_new/`. Without one the screen draws
  /// a plain branded panel.
  final String? image;

  /// Optional silent clip that plays over [image] and repeats: an animated WebP
  /// in `assets/whats_new/`, 16:9 and under 2 MB, that shows every update in
  /// the version. How to make one: docs/release-notes.md. [image] stays required
  /// with it, as the backup.
  final String? clip;
  final List<String> improved;
  final List<String> fixed;
}

/// Newest first. Add an entry here with every version bump; a test fails when
/// the pubspec version has none. It ships inside the app, so the screen always
/// describes the version that is actually installed and works offline.
const whatsNewReleases = <WhatsNewRelease>[
  WhatsNewRelease(
    version: '2.1.8',
    date: 'January 1, 2027',
    headline: 'Every plan and top-up is under ₹100',
    summary: 'Pro is now ₹59 and Titan is ₹99, each for 30 days. Top-ups are ₹29, ₹49, ₹79 and ₹99.',
    image: 'assets/whats_new/2.1.8.webp',
    clip: 'assets/whats_new/2.1.8-clip.webp',
    improved: [
      'Buy your plan again at any time: the new 30 days start when the current ones end',
      'See the day your plan ends on the Plans & top-ups screen',
      'Chats are now saved on your phone, so messages older than 30 days stay there to read',
      'A New Year 2027 logo',
    ],
    fixed: [
      'The first option chain you open no longer keeps loading forever',
      'The glossary now gives the right NIFTY lot size: 65 units',
      'The rating pop-up after a profit is easy to read in dark mode',
      'Leaving Titans chat while it loads no longer crashes the app',
      'Closing the screen during an email sign-in no longer crashes the app',
      'Leaving Support tickets while they load no longer crashes the app',
    ],
  ),
  WhatsNewRelease(
    version: '2.1.7',
    date: 'December 23, 2026',
    headline: 'Take a screenshot, share it right away',
    summary: 'Send it straight to Titans Room, a group, a friend or another app. Works on Android 14 and newer.',
    image: 'assets/whats_new/2.1.7.webp',
    improved: [
      'Opening a chat now clears its notifications from your phone',
      "What's New plays a longer video that covers all the recent updates",
    ],
  ),
  WhatsNewRelease(
    version: '2.1.6',
    date: 'December 23, 2026',
    headline: 'Private chats and groups with friends',
    summary: 'Every friend now has a separate chat that only you two can see. Make groups too: they stay pinned on top.',
    image: 'assets/whats_new/2.1.6.webp',
    improved: [
      'Tag anyone in a group with @, or use @everyone',
      'Edit profile: change your name, bio, phone number and email in one place',
      'Zoom out as well as in when you set your profile photo',
      'Chat rules for friends chats, groups and Titans Room: messages with abusive words are not sent',
    ],
    fixed: [
      'Profile photos now show in friends chats and Titans Room',
    ],
  ),
  WhatsNewRelease(
    version: '2.1.5',
    date: 'December 22, 2026',
    headline: 'Add friends and chat with them',
    summary: 'Friends have their own chat and their own leaderboard. Find them from the top of your Profile.',
    image: 'assets/whats_new/2.1.5.webp',
    improved: [
      'Friends chat: drag to reply, send voice messages and photos, and react',
      'Tag @friends in Titans Room, and see how you rank among your friends',
      'Add your photo, and tap anyone to see their trading profile',
      'From December 28, the Titans Cup winner gets their Cup profit added to their virtual wallet',
      'Choose the sound of each alert: 41 new sounds, or up to 10 seconds of your own song',
      'What If is rebuilt, now with US, European and Pakistani stocks',
      'Autopsy grades your open trades from S to F, and Analytics counts them too',
    ],
    fixed: [
      'What If no longer fails on popular stocks or uses up your free try on the example',
      'Text keeps its proper font when your connection is weak',
    ],
  ),
  WhatsNewRelease(
    version: '2.1.4',
    date: 'December 22, 2026',
    headline: 'US stocks are coming to the Titans Cup',
    summary: 'Pick from the full market list, and watch your Cup trades move live. US stocks join on Monday, December 28.',
    improved: [
      'Titans Cup: browse every NSE share and coin in one list, plus US stocks from December 28',
      'Titans Cup: My trades updates by itself, with Buy and Sell on every holding',
      'Titans Cup: the leaderboard shows everyone who joined',
      'Portfolio shows the full option name, your lots and your average price',
      'The option chart now shows the option itself, not the share',
    ],
    fixed: [
      'NSE option prices no longer get stuck at ₹0.05: they start from the last market close and move with the share',
    ],
  ),
  WhatsNewRelease(
    version: '2.1.3',
    date: 'December 22, 2026',
    headline: 'Trading just got a lot smoother',
    summary: 'Buy with an amount instead of counting shares, and let your orders watch the price for you.',
    image: 'assets/whats_new/2.1.3.webp',
    improved: [
      'Buy by amount: tap ₹500, ₹1,000 or Max, even for part of a share',
      'Stop-loss orders now watch the price for you',
      'Orders, including US shares, wait until they fill or you cancel',
      'Reply and tag people in Titans Room, with alerts only when it\'s about you',
      'Every alert has its own sound, so you know what happened without looking',
    ],
    fixed: [
      'Option profits now show correctly',
      'If a payment is cut off midway, the app checks whether it went through',
      'No more crash when trading options or futures you already hold',
    ],
  ),
  WhatsNewRelease(
    version: '2.1.2',
    date: 'December 19, 2026',
    headline: 'A fresh Titans Cup every week',
    summary: 'See when a new week starts, and join in one tap after your first trade.',
    improved: [
      'See when a new Titans Cup week starts and how many players have joined',
      'Clearer order confirmations that show exactly what you bought or sold',
      'Friendlier screens when you\'re offline, and Report a problem in Profile',
    ],
  ),
  WhatsNewRelease(
    version: '2.1.1',
    date: 'December 18, 2026',
    headline: 'Titans Cup on your Home screen',
    summary: 'With a countdown and a one-tap Join button.',
    improved: [
      'Titans Cup is on your Home screen, with a countdown and one-tap Join',
      'The Compete tab opens on the Titans Cup, with the Weekly League one tap away',
    ],
  ),
];

/// What to show after an update: the newest release the user has not seen, and
/// older ones for the collapsed section.
class WhatsNewContent {
  const WhatsNewContent(this.release, this.earlier, {required this.sinceLastUpdate});
  final WhatsNewRelease release;
  final List<WhatsNewRelease> earlier;

  /// False when the version updated from is unknown, which is everyone coming
  /// from a build older than this screen. [earlier] is then just recent history.
  final bool sinceLastUpdate;
}

Version? _parse(String? v) {
  try {
    return v == null ? null : Version.parse(v);
  } catch (_) {
    return null;
  }
}

/// Null when there is nothing new to tell someone on [installed] who last saw
/// [seen].
WhatsNewContent? whatsNewFor(String installed, String? seen, {List<WhatsNewRelease> releases = whatsNewReleases}) {
  final now = _parse(installed);
  if (now == null) return null;
  final last = _parse(seen);
  final unseen = [
    for (final r in releases)
      if (Version.parse(r.version) <= now && (last == null || Version.parse(r.version) > last)) r,
  ];
  if (unseen.isEmpty) return null;
  return WhatsNewContent(unseen.first, unseen.sublist(1), sinceLastUpdate: last != null);
}

const _seenKey = 'whats_new_seen_version';

/// Call before anything else in `main` writes a preference. Empty preferences
/// mean a brand-new install, and a new user has no "new" to read about.
Future<void> skipWhatsNewOnFreshInstall() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getKeys().isNotEmpty) return;
    await prefs.setString(_seenKey, (await PackageInfo.fromPlatform()).version);
  } catch (_) {
    // Worst case a new user sees the screen once.
  }
}

/// The content to show now, or null. Marks it seen, so each update shows once.
Future<WhatsNewContent?> takeWhatsNew() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    final installed = (await PackageInfo.fromPlatform()).version;
    final seen = prefs.getString(_seenKey);
    if (seen == installed) return null;
    await prefs.setString(_seenKey, installed);
    return whatsNewFor(installed, seen);
  } catch (_) {
    return null;
  }
}
