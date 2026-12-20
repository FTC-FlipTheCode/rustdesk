import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

/// Brand palette of the agent, the same as the technician panel (panel/css/panel.css).
class YpColors {
  static const bg = Color(0xFFF6FAEC);
  static const surface = Color(0xFFFFFFFF);
  static const border = Color(0xFFDEE8CB);
  static const borderStrong = Color(0xFFCCD8B8);
  static const text = Color(0xFF1B2B1F);
  static const body = Color(0xFF44503F);
  static const muted = Color(0xFF5C685A);
  static const lime = Color(0xFFB1E441);
  static const onLime = Color(0xFF0B3B1A);
  static const green = Color(0xFF107031);
  static const greenSoft = Color(0xFFE9F7C8);
  static const greenTint = Color(0xFFF3FBE3);
  static const online = Color(0xFF2E9E4F);
  static const offline = Color(0xFFD97706);
}

const kYpFont = 'OpenSans';

/// Open Sans for everything under [child], including buttons and inputs.
class YpTheme extends StatelessWidget {
  final Widget child;
  const YpTheme({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final base = Theme.of(context);
    return Theme(
      data: base.copyWith(
        textTheme: base.textTheme.apply(fontFamily: kYpFont),
        primaryTextTheme: base.primaryTextTheme.apply(fontFamily: kYpFont),
        colorScheme: base.colorScheme.copyWith(primary: YpColors.green),
      ),
      child: DefaultTextStyle.merge(style: const TextStyle(fontFamily: kYpFont), child: child),
    );
  }
}

/// The "Я ПОМОГУ!" logo (drawn for light backgrounds).
class YpLogo extends StatelessWidget {
  final double width;
  const YpLogo({super.key, this.width = 150});
  @override
  Widget build(BuildContext context) =>
      SvgPicture.asset('assets/yp_logo.svg', width: width, semanticsLabel: 'Я ПОМОГУ!');
}

/// The round brand mark, for small places such as the connection request window.
class YpMark extends StatelessWidget {
  final double size;
  const YpMark({super.key, this.size = 44});
  @override
  Widget build(BuildContext context) => SvgPicture.asset('assets/yp_icon.svg', width: size, height: size);
}

/// WCAG contrast ratio of two opaque colours (1…21); text needs ≥ 4.5 (AA).
double contrastRatio(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  final hi = la > lb ? la : lb, lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}
