import 'package:flutter/material.dart';

import 'liquid_glass.dart';

/// iOS の Liquid Glass の丸ボタン（Figma: Regular / Small / Dark）。
/// ガラスは iOS 本来のもの（[LiquidGlass]）。
class GlassCircleButton extends StatelessWidget {
  final double size;
  final VoidCallback onTap;
  final Widget child;

  /// false なら iOS のガラスを使わず半透明の丸で描く（[LiquidGlass.native]）。
  /// 縮めて描く画面（FittedBox の中など）でネイティブのビューを置くと、
  /// まわりが黒く抜けることがある。
  final bool native;

  const GlassCircleButton({
    super.key,
    required this.size,
    required this.onTap,
    required this.child,
    this.native = true,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: LiquidGlass(
        native: native,
        child: SizedBox(
          width: size,
          height: size,
          child: Center(child: child),
        ),
      ),
    );
  }
}
