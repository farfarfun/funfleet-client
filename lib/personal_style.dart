import 'package:material_ui/material_ui.dart';

// Explicit component styles may replace the inherited text theme.
const fleetFonts = ['FleetSC'];
const ink = Color(0xff111827);
const muted = Color(0xff6b7280);
const line = Color(0xffe5e7eb);
const panel = Color(0xfff3f4f6);
const selectedSurface = Color(0xffe9edf2);
const positive = Color(0xff098760);

ThemeData personalTheme([Brightness brightness = Brightness.light]) {
  final dark = brightness == Brightness.dark;
  final background = dark ? const Color(0xff111318) : Colors.white;
  final text = dark ? const Color(0xfff3f4f6) : ink;
  final hint = dark ? const Color(0xffa7afbc) : muted;
  final border = dark ? const Color(0xff30343c) : line;
  final subtle = dark ? const Color(0xff20232a) : panel;
  final selected = dark ? const Color(0xff30353f) : selectedSurface;
  const shape = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(Radius.circular(8)),
  );
  final outlined = shape.copyWith(side: BorderSide(color: border));
  final outline = OutlineInputBorder(
    borderRadius: BorderRadius.circular(8),
    borderSide: BorderSide(color: border),
  );
  final heading = TextStyle(
    fontFamilyFallback: fleetFonts,
    fontSize: 16,
    fontWeight: FontWeight.w600,
    color: text,
  );
  final caption = TextStyle(
    fontFamilyFallback: fleetFonts,
    fontSize: 13,
    height: 1.45,
    color: hint,
  );
  return ThemeData(
    brightness: brightness,
    fontFamilyFallback: fleetFonts,
    colorScheme: ColorScheme.fromSeed(seedColor: ink, brightness: brightness)
        .copyWith(
          primary: text,
          onPrimary: background,
          secondary: text,
          onSecondary: background,
          surface: background,
          onSurface: text,
          onSurfaceVariant: hint,
          outlineVariant: border,
          surfaceContainerLow: subtle,
          surfaceContainer: subtle,
          surfaceContainerHighest: selected,
          primaryContainer: subtle,
          onPrimaryContainer: text,
          secondaryContainer: selected,
          onSecondaryContainer: text,
          surfaceTint: Colors.transparent,
        ),
    scaffoldBackgroundColor: background,
    appBarTheme: AppBarTheme(
      backgroundColor: background,
      foregroundColor: text,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: heading,
      toolbarHeight: 56,
      shape: Border(bottom: BorderSide(color: border)),
      iconTheme: IconThemeData(color: hint, size: 21),
    ),
    dividerTheme: DividerThemeData(color: border, space: 1, thickness: 1),
    dialogTheme: DialogThemeData(
      backgroundColor: background,
      elevation: 0,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: border),
      ),
      titleTextStyle: heading.copyWith(fontSize: 18),
      contentTextStyle: TextStyle(
        fontFamilyFallback: fleetFonts,
        fontSize: 14,
        height: 1.5,
        color: text,
      ),
    ),
    cardTheme: CardThemeData(color: background, shape: outlined, elevation: 0),
    popupMenuTheme: PopupMenuThemeData(
      color: background,
      shape: outlined,
      elevation: 3,
      textStyle: TextStyle(
        fontFamilyFallback: fleetFonts,
        color: text,
        fontSize: 14,
      ),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: background,
      showDragHandle: true,
    ),
    drawerTheme: DrawerThemeData(backgroundColor: background),
    listTileTheme: ListTileThemeData(
      shape: shape,
      iconColor: hint,
      selectedColor: text,
      selectedTileColor: selected,
      dense: true,
      titleTextStyle: TextStyle(
        fontFamilyFallback: fleetFonts,
        color: text,
        fontWeight: FontWeight.w500,
        fontSize: 14,
        height: 1.45,
      ),
      subtitleTextStyle: caption,
      contentPadding: const EdgeInsets.symmetric(horizontal: 10),
      minLeadingWidth: 20,
      horizontalTitleGap: 10,
    ),
    chipTheme: ChipThemeData(
      backgroundColor: background,
      selectedColor: selected,
      shape: shape,
      side: BorderSide(color: border),
      labelStyle: TextStyle(
        fontFamilyFallback: fleetFonts,
        color: text,
        fontSize: 13,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        shape: shape,
        side: BorderSide(color: border),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(shape: shape),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(44, 42),
        shape: shape,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        textStyle: const TextStyle(
          fontFamilyFallback: fleetFonts,
          fontWeight: FontWeight.w600,
          fontSize: 14,
        ),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      border: outline,
      enabledBorder: outline,
      focusedBorder: outline.copyWith(
        borderSide: BorderSide(color: text, width: 1.5),
      ),
      filled: true,
      fillColor: background,
      hintStyle: caption.copyWith(fontSize: 14),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
    ),
  );
}

class FleetMark extends StatelessWidget {
  const FleetMark({super.key, this.size = 32});
  final double size;
  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      color: ink,
      borderRadius: BorderRadius.circular(size * .28),
    ),
    child: Icon(
      Icons.navigation_rounded,
      color: const Color(0xffffffff),
      size: size * .67,
    ),
  );
}

/// Keep the target selection and the first message in the same viewport.
class SetupField extends StatelessWidget {
  const SetupField(this.label, this.icon, this.child, {super.key});
  final String label;
  final Widget icon;
  final Widget child;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(
        label,
        style: const TextStyle(
          fontSize: 13,
          color: muted,
          fontWeight: FontWeight.w500,
        ),
      ),
      const SizedBox(height: 6),
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        constraints: const BoxConstraints(minHeight: 40),
        decoration: BoxDecoration(
          border: Border.all(color: line),
          borderRadius: BorderRadius.circular(9),
        ),
        child: Row(
          children: [
            icon,
            const SizedBox(width: 9),
            Expanded(child: DropdownButtonHideUnderline(child: child)),
          ],
        ),
      ),
    ],
  );
}

class AgentBadge extends StatelessWidget {
  const AgentBadge(this.name, {super.key});
  final String name;

  @override
  Widget build(BuildContext context) {
    final (label, color) = switch (name.toLowerCase()) {
      'codex' => ('Cx', ink),
      'claude' => ('Cl', const Color(0xffbc5937)),
      'gemini' => ('Gm', const Color(0xff3566cb)),
      'opencode' => ('Op', positive),
      'kimi' => ('Km', const Color(0xff7755b6)),
      'copilot' => ('Co', const Color(0xff49556c)),
      _ => (name.characters.take(2).toString(), muted),
    };
    return ExcludeSemantics(
      child: Container(
        width: 18,
        height: 18,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(5),
        ),
        child: FittedBox(
          child: Text(
            label,
            style: const TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w600,
              color: Colors.white,
            ),
          ),
        ),
      ),
    );
  }
}
