import 'package:flutter/widgets.dart';

/// A route that shows nothing and removes itself on the next frame.
///
/// Used as `MaterialApp.onUnknownRoute`. The app navigates with
/// `Navigator.push`, never by name, so the only route names that reach the
/// Navigator come from the platform: a deep link such as the Google sign-in
/// callback. Those are already handled by Supabase, so this route just drops
/// them and leaves the user on the screen they were on.
class UnknownRouteSink extends PageRoute<void> {
  UnknownRouteSink(RouteSettings settings) : super(settings: settings);

  @override
  bool get opaque => false;

  @override
  bool get barrierDismissible => false;

  @override
  Color? get barrierColor => null;

  @override
  String? get barrierLabel => null;

  @override
  bool get maintainState => false;

  @override
  Duration get transitionDuration => Duration.zero;

  @override
  Duration get reverseTransitionDuration => Duration.zero;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return const _SelfRemovingPage();
  }
}

class _SelfRemovingPage extends StatefulWidget {
  const _SelfRemovingPage();

  @override
  State<_SelfRemovingPage> createState() => _SelfRemovingPageState();
}

class _SelfRemovingPageState extends State<_SelfRemovingPage> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final route = ModalRoute.of(context);
      if (route == null || !route.isActive) return;
      // removeRoute instead of pop: the sink can land on the stack under
      // another route (cold start builds "/" then the link), and pop would
      // close whatever is on top instead.
      Navigator.of(context).removeRoute(route);
    });
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
