import 'dart:ui';

import 'package:flutter/material.dart';

import '../../models.dart';
import '../app_scope.dart';
import '../v3/v3_tokens.dart';
import 'cover_image.dart';
import 'group_card.dart';
import 'motion/motion_widgets.dart';

class CoverBackdrop extends StatelessWidget {
  const CoverBackdrop({
    super.key,
    required this.drama,
    required this.overlay,
    this.sigma = 32,
    this.opacity = 0.85,
    this.decodeWidth = 96,
    this.alignment = Alignment.center,
  });
  // 模糊背景固定在低分辨率离屏渲染再放大，窗口缩放时复用 GPU 模糊纹理，
  // 不随窗口尺寸逐像素重算模糊（上游 09683df）。
  static const _blurSize = Size(160, 90);
  static const _blurScale = 5.0;
  final Drama drama;
  final Gradient overlay;
  final double sigma;
  final double opacity;

  /// 解码宽度。默认 96 只够模糊背景用；零/弱模糊全幅展示时必须按屏宽传高清值，
  /// 否则 96px 拉满一屏会糊成一团。
  final int decodeWidth;
  final Alignment alignment;

  @override
  Widget build(BuildContext context) {
    final fallback = ColoredBox(
      color: glassDarkOf(context)
          ? V3.ambientWarm
          : Theme.of(context).colorScheme.primaryContainer,
    );
    final cover = FadeSwitcher(
      child: SizedBox.expand(
        key: ValueKey(drama.id),
        child: DramaCover.imagesDisabled || drama.id.isEmpty
            ? fallback
            : CoverImage(
                key: ValueKey('${drama.id}\u0000${drama.cover}'),
                drama: drama,
                repository: AppScope.of(context).repository,
                placeholder: fallback,
                retryable: false,
                decodeWidth: decodeWidth,
                alignment: alignment,
              ),
      ),
    );
    // sigma 为 0 是全幅清晰展示（V3 剧照/手机 hero）：不挂模糊层、不用低分缓存，
    // 按调用方给的 decodeWidth/alignment 全尺寸渲染。
    final image = sigma <= 0
        ? RepaintBoundary(
            child: ClipRect(child: Opacity(opacity: opacity, child: cover)),
          )
        : ClipRect(
            child: FittedBox(
              fit: BoxFit.cover,
              child: SizedBox.fromSize(
                size: _blurSize,
                child: RepaintBoundary(
                  child: Opacity(
                    opacity: opacity,
                    child: ImageFiltered(
                      imageFilter: ImageFilter.blur(
                        sigmaX: sigma / _blurScale,
                        sigmaY: sigma / _blurScale,
                        tileMode: TileMode.clamp,
                      ),
                      child: cover,
                    ),
                  ),
                ),
              ),
            ),
          );
    return Stack(
      fit: StackFit.expand,
      children: [
        image,
        IgnorePointer(
          child: DecoratedBox(decoration: BoxDecoration(gradient: overlay)),
        ),
      ],
    );
  }
}
