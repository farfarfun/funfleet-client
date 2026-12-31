import 'package:material_ui/material_ui.dart';

const ink = Color(0xff111827);
const muted = Color(0xff6b7280);
const line = Color(0xffe5e7eb);
const panel = Color(0xfff3f4f6);
const selectedSurface = Color(0xffe9edf2);
const positive = Color(0xff098760);

ThemeData personalTheme() {
  const shape = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(Radius.circular(8)),
  );
  const outline = OutlineInputBorder(
    borderRadius: BorderRadius.all(Radius.circular(8)),
    borderSide: BorderSide(color: line),
  );
  return ThemeData(
    colorScheme: ColorScheme.fromSeed(seedColor: ink).copyWith(
      primary: ink,
      onPrimary: Colors.white,
      surface: Colors.white,
      onSurface: ink,
      onSurfaceVariant: muted,
      outlineVariant: line,
      surfaceContainerHighest: selectedSurface,
      secondaryContainer: selectedSurface,
    ),
    scaffoldBackgroundColor: Colors.white,
    appBarTheme: const AppBarTheme(
      backgroundColor: Colors.white,
      foregroundColor: ink,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        fontSize: 16,
        fontWeight: FontWeight.w600,
        color: ink,
      ),
    ),
    dividerTheme: const DividerThemeData(color: line, space: 1, thickness: 1),
    listTileTheme: const ListTileThemeData(
      shape: shape,
      iconColor: muted,
      selectedColor: ink,
      selectedTileColor: selectedSurface,
      dense: true,
      contentPadding: EdgeInsets.symmetric(horizontal: 10),
      minLeadingWidth: 20,
      horizontalTitleGap: 10,
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(44, 42),
        shape: shape,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      border: outline,
      enabledBorder: outline,
      focusedBorder: outline.copyWith(
        borderSide: const BorderSide(color: ink, width: 1.5),
      ),
      filled: true,
      fillColor: Colors.white,
      hintStyle: const TextStyle(color: muted, fontSize: 14),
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
