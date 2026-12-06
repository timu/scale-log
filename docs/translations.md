# Translating Scale Log

Scale Log is written in English. Other languages are optional files that the app reads from its
data folder, so a translation never needs a code change or a rebuild.

## Add a language

1. Copy [`strings-template.json`](strings-template.json) to a file named with the language code,
   for example `de.json`.
2. Set the header fields:
   - `_name`: the language's name as shown on the switch, for example `"Deutsch"`.
   - `_locale`: the locale used for dates, for example `"de-DE"`.
   - `_decimal_comma`: `true` if the language writes 77,25 rather than 77.25.
3. Translate each value in `strings`. Keep the keys unchanged; they are the English text.
   - Keep placeholders such as `{n}`, `{d}` or `{name}`. They can move within the sentence.
   - A few values hold HTML (`<i>`, `<b id="tzname"></b>`, `&amp;`). Keep the tags.
   - Leave out any string you don't translate: it stays in English.
4. Put the file in `~/Library/Application Support/ScaleLog/translations/`
   (menu bar icon → Open Data Folder, then make a `translations` folder).
5. Open the dashboard. A language switch appears next to the filters. The menu bar menu and
   reminders follow the chosen language.

Pull requests that add translation files to this folder are welcome.
