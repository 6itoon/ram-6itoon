"""Every text the app looks up has to be in both languages, with the same placeholders."""
import glob
import re
import sys

keys = set()
for path in glob.glob("GetMoreRam/**/*.swift", recursive=True):
    with open(path, encoding="utf-8") as file:
        keys.update(re.findall(r'"((?:[^"\\\n]|\\.)*)"\.(?:loc\b|localizeWithFormat)', file.read()))

placeholder = re.compile(r"%(?:\d+\$)?(?:@|d|\.\d+f)")
failed = False
for language in ("en", "fa"):
    with open(f"GetMoreRam/{language}.lproj/Localizable.strings", encoding="utf-8") as file:
        pairs = re.findall(r'^"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)";', file.read(), re.M)
    names = [key for key, _ in pairs]
    for key in sorted(keys - set(names)):
        print(f"{language}: missing: {key}")
        failed = True
    for key in sorted({key for key in names if names.count(key) > 1}):
        print(f"{language}: twice: {key}")
        failed = True
    for key, value in pairs:
        # "%1$@" and "%@" stand for the same thing.
        kinds = [sorted(re.sub(r"\d+\$", "", found) for found in placeholder.findall(text)) for text in (key, value)]
        if kinds[0] != kinds[1]:
            print(f"{language}: placeholders differ: {key}")
            failed = True
print(f"{len(keys)} texts checked")
sys.exit(failed)
