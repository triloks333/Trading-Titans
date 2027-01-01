/// The sounds people can choose from in Settings > Notification sounds.
///
/// Every file is built by `scripts/sounds/make_notification_sounds.py` into
/// `res/raw`. Phones store the file name, so never rename or remove one: anyone who
/// chose it would lose their sound. New sounds can be added freely.
class LibrarySound {
  const LibrarySound(this.file, this.title);

  /// `res/raw` name, without extension.
  final String file;
  final String title;
}

const List<(String, List<LibrarySound>)> kNotificationSoundLibrary = [
  (
    'Trading Titans',
    [
      LibrarySound('order_executed', 'Titans signature'),
      LibrarySound('broadcast', 'Two notes'),
      LibrarySound('league', 'Champion'),
      LibrarySound('reward', 'Sparkle'),
      LibrarySound('price_alert', 'Double ring'),
      LibrarySound('news', 'Ding-dong'),
      LibrarySound('chat', 'Bubbles'),
      LibrarySound('friends_chat', 'Hello'),
      LibrarySound('order_pending', 'Two taps'),
      LibrarySound('order_failed', 'Falling'),
      LibrarySound('risk_alert', 'Careful'),
    ],
  ),
  (
    'Money',
    [
      LibrarySound('lib_money_coin', 'Coin'),
      LibrarySound('lib_money_coins', 'Coins'),
      LibrarySound('lib_money_cash_register', 'Cash register'),
      LibrarySound('lib_money_ticker', 'Ticker tape'),
      LibrarySound('lib_money_rally', 'Rally'),
      LibrarySound('lib_money_dip', 'Dip'),
      LibrarySound('lib_money_vault', 'Vault'),
    ],
  ),
  (
    'Bells',
    [
      LibrarySound('lib_bell_opening', 'Opening bell'),
      LibrarySound('lib_bell_temple', 'Temple bell'),
      LibrarySound('lib_bell_tiny', 'Tiny bell'),
      LibrarySound('lib_bell_bicycle', 'Bicycle bell'),
      LibrarySound('lib_bell_wind_chime', 'Wind chime'),
      LibrarySound('lib_bell_doorbell', 'Doorbell'),
      LibrarySound('lib_bell_glass', 'Glass'),
    ],
  ),
  (
    'Calm',
    [
      LibrarySound('lib_calm_marimba', 'Marimba'),
      LibrarySound('lib_calm_kalimba', 'Kalimba'),
      LibrarySound('lib_calm_harp', 'Harp'),
      LibrarySound('lib_calm_guitar', 'Guitar'),
      LibrarySound('lib_calm_dawn', 'Dawn'),
      LibrarySound('lib_calm_drop', 'Water drop'),
      LibrarySound('lib_calm_stream', 'Stream'),
    ],
  ),
  (
    'Digital',
    [
      LibrarySound('lib_digital_blip', 'Blip'),
      LibrarySound('lib_digital_level_up', 'Level up'),
      LibrarySound('lib_digital_power_up', 'Power up'),
      LibrarySound('lib_digital_laser', 'Laser'),
      LibrarySound('lib_digital_sonar', 'Sonar'),
      LibrarySound('lib_digital_radar', 'Radar'),
      LibrarySound('lib_digital_morse', 'Morse'),
      LibrarySound('lib_digital_robot', 'Robot'),
    ],
  ),
  (
    'Bold',
    [
      LibrarySound('lib_bold_fanfare', 'Fanfare'),
      LibrarySound('lib_bold_victory', 'Victory'),
      LibrarySound('lib_bold_horn', 'Horn'),
      LibrarySound('lib_bold_gong', 'Gong'),
      LibrarySound('lib_bold_drums', 'Drums'),
      LibrarySound('lib_bold_alarm', 'Alarm'),
    ],
  ),
  (
    'Short',
    [
      LibrarySound('lib_short_tick', 'Tick'),
      LibrarySound('lib_short_tap', 'Tap'),
      LibrarySound('lib_short_pop', 'Pop'),
      LibrarySound('lib_short_knock', 'Knock'),
      LibrarySound('lib_short_ping', 'Ping'),
    ],
  ),
];
