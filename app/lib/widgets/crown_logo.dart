import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

/// A festive logo shown in place of the normal one. New Year 2027 from
/// 1 January 2027; set to '' to bring the normal logo back.
const String kFestiveLogoAsset = 'assets/logo/logo_newyear.png';

class CrownLogo extends StatelessWidget {
  final double size;
  final bool withRing;

  const CrownLogo({super.key, this.size = 64, this.withRing = true});

  @override
  Widget build(BuildContext context) {
    if (kFestiveLogoAsset.isNotEmpty) {
      return Image.asset(
        kFestiveLogoAsset,
        width: size,
        height: size,
        filterQuality: FilterQuality.medium,
      );
    }
    if (withRing) {
      return Container(
        width: size,
        height: size,
        padding: EdgeInsets.all(size * 0.08),
        decoration: BoxDecoration(
          color: const Color(0xFFF9F6EE),
          shape: BoxShape.circle,
          border: Border.all(
            color: const Color(0xFFC9A227),
            width: size * 0.02,
          ),
        ),
        child: SvgPicture.asset(
          'assets/surya_yantra_icon-1.svg',
          fit: BoxFit.contain,
        ),
      );
    }
    return SizedBox(
      width: size,
      height: size,
      child: SvgPicture.asset(
        'assets/surya_yantra_icon-1.svg',
        fit: BoxFit.contain,
      ),
    );
  }
}

