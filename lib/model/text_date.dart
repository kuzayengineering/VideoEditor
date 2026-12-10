import 'project.dart';

const _months = {
  'jan': 1,
  'feb': 2,
  'mar': 3,
  'apr': 4,
  'may': 5,
  'jun': 6,
  'jul': 7,
  'aug': 8,
  'sep': 9,
  'oct': 10,
  'nov': 11,
  'dec': 12,
};

/// A date written in [text], such as "December 10, 2026", "Dec. 10th 2026",
/// "10 December 2026", "12/10/2026" (month first) or "2026-12-10".
/// It is midday on that day (local time), so time zones can't move it to
/// another day. Null if there is no whole date in the text.
DateTime? dateInText(String text) {
  final t = text.toLowerCase();
  const month = r'(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.?';
  const day = r'(\d{1,2})(?:st|nd|rd|th)?';
  const year = r'(\d{4})';
  DateTime? make(int y, int m, int d) {
    if (m < 1 || m > 12 || d < 1 || d > 31 || y < 1970 || y > 2100) {
      return null;
    }
    final date = DateTime(y, m, d, 12);
    return date.month == m ? date : null; // e.g. not February 30
  }

  // December 10, 2026
  var m = RegExp('\\b$month\\s+$day,?\\s+$year\\b').firstMatch(t);
  if (m != null) {
    return make(int.parse(m[3]!), _months[m[1]!]!, int.parse(m[2]!));
  }
  // 10 December 2026
  m = RegExp('\\b$day\\s+(?:of\\s+)?$month,?\\s+$year\\b').firstMatch(t);
  if (m != null) {
    return make(int.parse(m[3]!), _months[m[2]!]!, int.parse(m[1]!));
  }
  // 2026-12-10
  m = RegExp(r'\b(\d{4})[-/.](\d{1,2})[-/.](\d{1,2})\b').firstMatch(t);
  if (m != null) {
    return make(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
  }
  // 12/10/2026 (month first, as in the US)
  m = RegExp(r'\b(\d{1,2})[/.-](\d{1,2})[/.-](\d{4})\b').firstMatch(t);
  if (m != null) {
    return make(int.parse(m[3]!), int.parse(m[1]!), int.parse(m[2]!));
  }
  return null;
}

/// The date in the project's earliest text overlay that has one (an opening
/// title such as "December 10, 2026"), with that text.
(DateTime, String)? openingTextDate(Project project) {
  final texts = [
    for (final track in project.textTracks)
      if (!track.captions)
        for (final c in track.clips)
          if (c.text != null) c,
  ]..sort((a, b) => a.startUs.compareTo(b.startUs));
  for (final c in texts) {
    final date = dateInText(c.text!.text);
    if (date != null) return (date, c.text!.text.trim());
  }
  return null;
}
