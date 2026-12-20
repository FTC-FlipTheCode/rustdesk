import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../agent_controller.dart';
import '../banners.dart';
import '../theme.dart';
import 'consent.dart' show openInBrowser;

// [agent] Task 36: banners at the top of the home screen.

/// Warning palette of an outage notice (dark text on light amber: contrast well above 4.5:1).
class YpOutageColors {
  static const bg = Color(0xFFFFF4E5);
  static const border = Color(0xFFF59E0B);
  static const icon = Color(0xFFB45309);
  static const title = Color(0xFF7C2D12);
  static const text = Color(0xFF431407);
}

class BannerList extends StatelessWidget {
  final AgentController ctrl;
  const BannerList({super.key, required this.ctrl});

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final list = ctrl.shownBanners;
      if (list.isEmpty) return const SizedBox.shrink();
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        for (final b in list)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: BannerCard(key: ValueKey(b.key), banner: b, ctrl: ctrl),
          ),
      ]);
    });
  }
}

class BannerCard extends StatefulWidget {
  final AgentBanner banner;
  final AgentController ctrl;
  const BannerCard({super.key, required this.banner, required this.ctrl});
  @override
  State<BannerCard> createState() => _BannerCardState();
}

class _BannerCardState extends State<BannerCard> {
  Future<Uint8List?>? _image;

  @override
  void initState() {
    super.initState();
    widget.ctrl.bannerShown(widget.banner);
    if (widget.banner.imageUrl != null) _image = widget.ctrl.bannerImage(widget.banner);
  }

  void _open() {
    final link = widget.banner.safeLink;
    if (link == null) return;
    widget.ctrl.bannerClicked(widget.banner);
    openInBrowser(link);
  }

  @override
  Widget build(BuildContext context) {
    final b = widget.banner;
    final outage = b.isOutage;
    final link = b.safeLink;
    final titleColor = outage ? YpOutageColors.title : YpColors.text;
    final textColor = outage ? YpOutageColors.text : YpColors.body;

    final body = Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      if (b.title.isNotEmpty)
        Text(b.title, style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700, color: titleColor)),
      if (b.title.isNotEmpty && b.text.isNotEmpty) const SizedBox(height: 4),
      if (b.text.isNotEmpty) Text(b.text, style: TextStyle(fontSize: 13, color: textColor, height: 1.45)),
      if (link != null) ...[
        const SizedBox(height: 6),
        InkWell(
          onTap: _open,
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Text('Подробнее', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600,
                color: outage ? YpOutageColors.title : YpColors.green, decoration: TextDecoration.underline,
                decorationColor: outage ? YpOutageColors.title : YpColors.green)),
            const SizedBox(width: 4),
            Icon(Icons.open_in_new, size: 14, color: outage ? YpOutageColors.title : YpColors.green),
          ]),
        ),
      ],
    ]);

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
      decoration: BoxDecoration(
        color: outage ? YpOutageColors.bg : YpColors.surface,
        border: outage
            ? const Border(
                left: BorderSide(color: YpOutageColors.border, width: 4),
                top: BorderSide(color: YpOutageColors.border),
                right: BorderSide(color: YpOutageColors.border),
                bottom: BorderSide(color: YpOutageColors.border))
            : Border.all(color: YpColors.border),
        borderRadius: outage ? null : BorderRadius.circular(14),
      ),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (outage) ...[
          const Padding(
            padding: EdgeInsets.only(top: 1),
            child: Icon(Icons.warning_amber_rounded, size: 24, color: YpOutageColors.icon),
          ),
          const SizedBox(width: 12),
        ],
        if (_image != null)
          FutureBuilder<Uint8List?>(
            future: _image,
            builder: (context, snap) {
              final bytes = snap.data;
              if (bytes == null) return const SizedBox.shrink();
              final img = ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 180, maxHeight: 110),
                  child: Image.memory(bytes, fit: BoxFit.contain,
                      errorBuilder: (_, __, ___) => const SizedBox.shrink()),
                ),
              );
              return Padding(
                padding: const EdgeInsets.only(right: 14),
                child: link == null ? img : MouseRegion(
                    cursor: SystemMouseCursors.click, child: GestureDetector(onTap: _open, child: img)),
              );
            },
          ),
        Expanded(child: body),
        if (b.canClose)
          IconButton(
            tooltip: 'Скрыть',
            onPressed: () => widget.ctrl.closeBanner(b),
            icon: const Icon(Icons.close, size: 18, color: YpColors.muted),
            visualDensity: VisualDensity.compact,
          )
        else
          const SizedBox(width: 8),
      ]),
    );
  }
}
