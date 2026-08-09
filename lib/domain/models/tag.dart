import 'package:flutter/foundation.dart';

/// A transaction category. Colour is decorative — [icon] (a glyph) plus [name]
/// always carry the meaning.
@immutable
class Tag {
  const Tag({
    required this.id,
    required this.name,
    this.icon,
    this.colorTone = const [0xFFEDECE6, 0xFF4C4F47],
    this.sortOrder = 0,
    this.isDefault = false,
    this.usageCount = 0,
    this.archived = false,
  });

  final String id;
  final String name;
  final String? icon;
  final List<int> colorTone;
  final int sortOrder;
  final bool isDefault;
  final int usageCount;
  final bool archived;

  /// Badge glyph — the first letter of the name in the tag's tint colour.
  /// (Emoji icons render unreliably across environments, so tags use a letter
  /// monogram like account badges; [icon] is retained in data but not shown.)
  String get glyph => name.isEmpty ? '#' : name[0].toUpperCase();

  Map<String, dynamic> toMap() => {
        'name': name,
        'icon': icon,
        'colorTone': colorTone,
        'sortOrder': sortOrder,
        'isDefault': isDefault,
        'usageCount': usageCount,
        'archived': archived,
      };

  factory Tag.fromMap(String id, Map<String, dynamic> m) => Tag(
        id: id,
        name: m['name'] as String,
        icon: m['icon'] as String?,
        colorTone: (m['colorTone'] as List?)?.cast<int>() ??
            const [0xFFEDECE6, 0xFF4C4F47],
        sortOrder: (m['sortOrder'] as num?)?.toInt() ?? 0,
        isDefault: m['isDefault'] as bool? ?? false,
        usageCount: (m['usageCount'] as num?)?.toInt() ?? 0,
        archived: m['archived'] as bool? ?? false,
      );

  /// The 11 default tags seeded on first launch (design order).
  /// `[name, glyph, bgARGB, fgARGB]`.
  static const List<List<Object>> defaults = [
    ['Groceries', '🛒', 0xFFE6F1EA, 0xFF1F5D3F],
    ['Dining', '🍽', 0xFFFBF3E2, 0xFF8A5A12],
    ['Shopping', '🛍', 0xFFF3E9F3, 0xFF6B3F6B],
    ['Transport', '🚕', 0xFFE4EAF6, 0xFF2A4A7C],
    ['Utilities & Bills', '💡', 0xFFEDECE6, 0xFF4C4F47],
    ['Rent & Housing', '🏠', 0xFFFBEFEB, 0xFFA8402C],
    ['Healthcare', '➕', 0xFFE6F1EA, 0xFF1F5D3F],
    ['Entertainment', '🎬', 0xFFF3E9F3, 0xFF6B3F6B],
    ['Salary & Income', '💰', 0xFFE6F1EA, 0xFF1F5D3F],
    ['Investments', '📈', 0xFFE7EEF9, 0xFF31558A],
    ['Uncategorized', '•', 0xFFEDECE6, 0xFF4C4F47],
  ];

  static List<Tag> seedDefaults() => [
        for (var i = 0; i < defaults.length; i++)
          Tag(
            id: 'default_${(defaults[i][0] as String).toLowerCase().replaceAll(RegExp(r'[^a-z]'), '')}',
            name: defaults[i][0] as String,
            // icon intentionally omitted — tags render a first-letter monogram
            // (emoji rendered unreliably). The glyph derives from the name.
            colorTone: [defaults[i][2] as int, defaults[i][3] as int],
            sortOrder: i,
            isDefault: true,
          ),
      ];
}

/// Keeps the "Uncategorized" default tag undeletable.
extension TagRules on Tag {
  /// Matched by seeded id as well as name, so a renamed placeholder stays a
  /// placeholder — undeletable here, and still withheld from the voice parse's
  /// tag list (where offering it would let a parse land on it instead of
  /// proposing a real category).
  bool get isProtected =>
      name == 'Uncategorized' || id == 'default_uncategorized';
}
