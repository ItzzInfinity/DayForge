import 'package:flutter/material.dart';

/// Caps content width so lists and forms keep a readable line length on
/// desktop windows; a no-op on phone-width layouts.
class ContentWidth extends StatelessWidget {
  const ContentWidth({super.key, required this.child, this.wide = false});

  static const maxWidth = 840.0;

  /// Screens that lay out two columns on big windows (Today, Progress) get
  /// room for them; everything else stays at a readable single-column width.
  static const wideMaxWidth = 1280.0;

  /// Width at which two-column layouts kick in.
  static const twoColumnBreakpoint = 900.0;

  final bool wide;

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: wide ? wideMaxWidth : maxWidth),
        child: child,
      ),
    );
  }
}

/// Lays [children] out in two equal columns, row by row (cards of different
/// heights simply top-align). One column when [twoColumns] is false.
List<Widget> inColumns(List<Widget> children, {required bool twoColumns}) {
  if (!twoColumns) return children;
  return [
    for (var i = 0; i < children.length; i += 2)
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: children[i]),
          Expanded(
            child: i + 1 < children.length
                ? children[i + 1]
                : const SizedBox.shrink(),
          ),
        ],
      ),
  ];
}
