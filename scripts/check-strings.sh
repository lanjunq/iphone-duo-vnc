#!/bin/zsh
# Checks that every piece of interface text has its Chinese translation (spec/README.md, "界面文案";
# how to add text: App/README.md, "Interface text").
#
#   zsh scripts/check-strings.sh            # check; exit 1 on any problem (run by scripts/build-app.sh)
#   zsh scripts/check-strings.sh --sync     # first add new keys to / drop stale keys from the catalogs
#
# It reads the strings Xcode extracted while compiling the Debug simulator build of scripts/build-app.sh
# (`*.stringsdata`, SWIFT_EMIT_LOC_STRINGS in project.yml) and compares them with the String Catalogs:
#   app target       → App/Localizable.xcstrings      (App/*.swift, Widget/MacWidgetViews.swift)
#   widget extension → Widget/Localizable.xcstrings
#   DuoVNCKit        → Sources/DuoVNCKit/Localizable.xcstrings
#   DuoVNCSession    → Sources/DuoVNCSession/Localizable.xcstrings
#   App Shortcuts    → App/AppShortcuts.xcstrings  (Siri phrases; each key is a phrase list whose zh-Hans
#                      is a `stringSet` of phrases, every one naming ${applicationName})
# Problems: a key missing from its catalog, a key without a translated zh-Hans value, a translation whose
# format specifiers differ from the key's, a catalog key no source uses any more, localizable text in
# any other target (the RFB* targets have none), an Info.plist usage description without a Chinese
# entry in App/InfoPlist.xcstrings, and Chinese characters left in a Swift string literal (the source
# text is English).
# `--sync` only edits the catalogs' key lists: new keys get no translation, so the check still fails
# until someone writes the zh-Hans value (in Xcode's catalog editor, or by hand in the JSON).
set -u
cd "$(dirname "$0")/.."
DD=${CHECK_STRINGS_DERIVED_DATA:-build/DerivedData-check}
[[ -d $DD/Build/Intermediates.noindex/DuoVNC.build/Debug-iphonesimulator ]] \
  || { echo "no Debug build in $DD; run zsh scripts/build-app.sh Debug first" >&2; exit 1 }
exec python3 -I - "$DD" "${1:-}" <<'PY'
import json, os, re, sys
dd, mode = sys.argv[1], sys.argv[2]
root = os.getcwd()
base = os.path.join(dd, 'Build/Intermediates.noindex/DuoVNC.build/Debug-iphonesimulator')
catalogs = {'DuoVNC.build': 'App/Localizable.xcstrings', 'UnfoldWidget.build': 'Widget/Localizable.xcstrings',
            'DuoVNCKit-t.build': 'Sources/DuoVNCKit/Localizable.xcstrings',
            'DuoVNCSession-t.build': 'Sources/DuoVNCSession/Localizable.xcstrings'}
# printf specifiers, and the ${name} placeholders of App Intents (parameter summaries, Siri phrases).
spec = re.compile(r'%(?:\d+\$)?(?:lld|ld|lu|llu|d|i|u|f|@|s|x|X|c|%)|\$\{\w+\}')
shortcuts_catalog = 'App/AppShortcuts.xcstrings'
phrases = {}
problems = []

used = {c: {} for c in catalogs.values()}
for target in sorted(os.listdir(base)):
    tdir = os.path.join(base, target)
    for dirpath, _, files in os.walk(tdir):
        for f in files:
            if not f.endswith('.stringsdata') or f.startswith(('GeneratedStringSymbols', 'resource_bundle_accessor')):
                continue
            data = json.load(open(os.path.join(dirpath, f)))
            src = data.get('source', '')
            if not os.path.exists(src):
                continue  # a deleted file's leftover
            for table, entries in data.get('tables', {}).items():
                for e in entries:
                    # App Intents metadata (a parameter summary) has no line.
                    where = '%s:%s' % (os.path.relpath(src, root), e.get('location', {}).get('startingLine', '?'))
                    if target == 'DuoVNC.build' and table == 'AppShortcuts':
                        phrases.setdefault(e['key'], (where, e.get('values', [e['key']])))
                    elif target not in catalogs:
                        problems.append('%s: localizable text outside the app, widget, DuoVNCKit and DuoVNCSession: %r' % (where, e['key']))
                    elif table != 'Localizable':
                        problems.append('%s: table %s is not used in this project: %r' % (where, table, e['key']))
                    else:
                        used[catalogs[target]].setdefault(e['key'], where)

def load(path):
    return json.load(open(path, encoding='utf-8'))
def save(path, cat):
    text = json.dumps(cat, ensure_ascii=False, indent=2, sort_keys=True, separators=(',', ' : '))
    open(path, 'w', encoding='utf-8').write(text + '\n')

for path, keys in used.items():
    cat = load(path)
    strings = cat.setdefault('strings', {})
    if mode == '--sync':
        for k in keys:
            strings.setdefault(k, {})
        for k in [k for k in strings if k not in keys]:
            del strings[k]
        save(path, cat)
    for k, where in sorted(keys.items(), key=lambda kv: kv[1]):
        if k not in strings:
            problems.append('%s: %r is not in %s (run with --sync)' % (where, k, path)); continue
        unit = strings[k].get('localizations', {}).get('zh-Hans', {}).get('stringUnit', {})
        value = unit.get('value', '')
        if unit.get('state') != 'translated' or not value:
            problems.append('%s: %r has no zh-Hans translation in %s' % (where, k, path)); continue
        a = sorted(re.sub(r'\d+\$', '', m) for m in spec.findall(k))
        b = sorted(re.sub(r'\d+\$', '', m) for m in spec.findall(value))
        if a != b:
            problems.append('%s: %r and its zh-Hans %r have different format specifiers' % (where, k, value))
    for k in strings:
        if k not in keys:
            problems.append('%s: %r is no longer used (run with --sync)' % (path, k))

# App Shortcuts phrases: the key is the first English phrase; the zh-Hans stringSet lists the Chinese ones.
cat = load(shortcuts_catalog)
strings = cat.setdefault('strings', {})
if mode == '--sync':
    for k in phrases:
        strings.setdefault(k, {})
    for k in [k for k in strings if k not in phrases]:
        del strings[k]
    save(shortcuts_catalog, cat)
for k, (where, values) in sorted(phrases.items()):
    if k not in strings:
        problems.append('%s: phrases %r are not in %s (run with --sync)' % (where, values, shortcuts_catalog)); continue
    unit = strings[k].get('localizations', {}).get('zh-Hans', {}).get('stringSet', {})
    zh = unit.get('values', [])
    if unit.get('state') != 'translated' or not zh:
        problems.append('%s: phrases %r have no zh-Hans stringSet in %s' % (where, values, shortcuts_catalog)); continue
    for v in zh:
        if '${applicationName}' not in v:
            problems.append('%s: zh-Hans phrase %r does not name ${applicationName}' % (shortcuts_catalog, v))
for k in strings:
    if k not in phrases:
        problems.append('%s: %r is no longer used (run with --sync)' % (shortcuts_catalog, k))
used[shortcuts_catalog] = phrases

# Info.plist usage descriptions.
info = open('project.yml', encoding='utf-8').read()
plist_keys = set(re.findall(r'^\s+(NS\w+UsageDescription):', info, re.M))
infocat = load('App/InfoPlist.xcstrings').get('strings', {})
for k in sorted(plist_keys):
    v = infocat.get(k, {}).get('localizations', {}).get('zh-Hans', {}).get('stringUnit', {})
    if v.get('state') != 'translated' or not v.get('value'):
        problems.append('project.yml: %s has no zh-Hans entry in App/InfoPlist.xcstrings' % k)

# Chinese characters in string literals of interface code (comments and test data are fine).
cjk = re.compile(r'"[^"\n]*[一-鿿　-〿＀-￯][^"\n]*"')
# APIs that take a String, not a LocalizedStringKey: a literal there is shown untranslated.
plain = re.compile(r'(\bvalue: |\.text = |\.placeholder = |accessibilityLabel = |accessibilityValue = |setTitle\(|title: |message: |errorMessage = |showToast\()"[A-Za-z]')
for d in ['App', 'Widget', 'Sources/DuoVNCKit', 'Sources/DuoVNCSession']:
    for dirpath, _, files in os.walk(d):
        for f in files:
            if not f.endswith('.swift'):
                continue
            p = os.path.join(dirpath, f)
            for n, line in enumerate(open(p, encoding='utf-8'), 1):
                if line.lstrip().startswith('//'):
                    continue
                code = line.split(' // ')[0]
                if cjk.search(code):
                    problems.append('%s:%d: Chinese in a string literal; write the English text and put the Chinese in the catalog' % (p, n))
                if d in ('App', 'Widget') and plain.search(code) and '@Parameter(' not in code:
                    problems.append('%s:%d: a plain String literal where text is shown; use String(localized:) (or Text(verbatim:) for text that is never translated)' % (p, n))

for p in problems:
    print(p)
total = sum(len(k) for k in used.values())
if problems:
    print('check-strings: %d problem(s) in %d strings' % (len(problems), total)); sys.exit(1)
print('check-strings: %d strings, all translated' % total)
PY
