#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Turns Adblock Plus filter lists (EasyList, EasyPrivacy) into one WebKit content rule list.

    scripts/filter-lists-to-content-rules.py OUTPUT.json LIST.txt [LIST.txt ...]

Only network filters are converted: a blocking filter becomes a "block" rule and an exception
(@@) an "ignore-previous-rules" rule placed after every block rule, since WebKit applies an
exception only to the rules before it in the same list. Element hiding (##), regular-expression
filters and filters with options WebKit cannot express (csp, redirect, removeparam and the like)
are left out, and so is a filter whose domain= list both includes and excludes sites, because a
WebKit trigger takes if-domain or unless-domain but not both. A $badfilter cancels its filter.
The output is the same for the same input, and the script prints what it kept and left out.
"""

import json
import re
import sys

# WebKit refuses a list over this many rules (maxRuleCount in WebCore's ContentExtensionParser.cpp).
WEBKIT_MAX_RULES = 150_000

# Filter list resource types and the WebKit resource-type each becomes. "object" (plug-ins) has
# no WebKit equivalent and WebKit loads no plug-ins, so it is dropped from a rule's types.
TYPES = {
    "script": "script",
    "image": "image",
    "stylesheet": "style-sheet",
    "font": "font",
    "media": "media",
    "xmlhttprequest": "raw",
    "websocket": "websocket",
    "ping": "ping",
    "other": "other",
    "popup": "popup",
    "subdocument": "document",
}
IGNORED_TYPES = {"object", "object-subrequest"}
ALL_TYPES = set(TYPES) - {"popup"}
# Options that change nothing WebKit can do differently, so the filter is kept as if they were absent.
NEUTRAL_OPTIONS = {"important"}
# Exception-only options about element hiding: an exception carrying only these is left out.
COSMETIC_EXCEPTIONS = {"elemhide", "ehide", "generichide", "ghide", "specifichide", "shide", "genericblock", "content"}
ALIASES = {"3p": "third-party", "1p": "first-party", "xhr": "xmlhttprequest", "css": "stylesheet",
           "frame": "subdocument", "from": "domain", "doc": "document"}

COSMETIC = re.compile(r"#[@?$%]{0,2}#")
SEPARATOR = "[^a-z0-9_.%-]"
DOMAIN_ANCHOR = "^[^:]+:(//)?([^/]+\\.)?"
SPECIAL = set(".+?()[]{}\\|$^")


class Skip(Exception):
    """A filter WebKit cannot express; the reason counts it in the summary."""


def pattern_to_regex(pattern):
    """The url-filter for a filter's address pattern, in the regular expression subset WebKit accepts."""
    if not pattern.isascii():
        raise Skip("non-ASCII pattern")
    if len(pattern) > 1 and pattern.startswith("/") and pattern.endswith("/"):
        raise Skip("regular expression")
    prefix, suffix = "", ""
    if pattern.startswith("||"):
        prefix, pattern = DOMAIN_ANCHOR, pattern[2:]
    elif pattern.startswith("|"):
        prefix, pattern = "^", pattern[1:]
    if pattern.endswith("|"):
        suffix, pattern = "$", pattern[:-1]
    out = []
    for char in pattern:
        if char == "*":
            if not out or out[-1] != ".*":
                out.append(".*")
        elif char == "^":
            out.append(SEPARATOR)
        elif char in SPECIAL:
            out.append("\\" + char)
        else:
            out.append(char)
    if not prefix:
        while out and out[0] == ".*":
            out.pop(0)
    if not suffix:
        while out and out[-1] == ".*":
            out.pop()
    body = "".join(out)
    if not body:
        if prefix or suffix:
            raise Skip("empty pattern")
        return ".*"
    return prefix + body + suffix


def domains(value):
    included, excluded = [], []
    for entry in value.split("|"):
        entry = entry.strip().lower()
        if not entry:
            continue
        negated = entry.startswith("~")
        name = entry[1:] if negated else entry
        if not name.isascii() or "*" in name or "/" in name or not re.fullmatch(r"[a-z0-9.-]+", name):
            raise Skip("domain WebKit cannot match")
        (excluded if negated else included).append("*" + name)
    if included and excluded:
        raise Skip("domain list both includes and excludes")
    return included, excluded


def split_options(text):
    """(pattern, options) for a network filter; options start at the last $ that is followed by options."""
    index = text.rfind("$")
    if index <= 0 or (text.startswith("/") and text.rfind("/") > index):
        return text, []
    tail = text[index + 1:]
    if not re.fullmatch(r"~?[a-z0-9-]+(=[^,]*)?(,~?[a-z0-9-]+(=[^,]*)?)*", tail, re.IGNORECASE):
        return text, []
    return text[:index], tail.split(",")


def convert(line):
    """The WebKit rules (as dicts) and whether they are exceptions, for one filter line."""
    exception = line.startswith("@@")
    pattern, options = split_options(line[2:] if exception else line)
    types, negated_types, trigger = set(), set(), {}
    whole_page = False
    for option in options:
        name, _, value = option.partition("=")
        name = name.lower()
        negated = name.startswith("~")
        name = ALIASES.get(name.lstrip("~"), name.lstrip("~"))
        if name in TYPES or name in IGNORED_TYPES:
            (negated_types if negated else types).add(name)
        elif name in ("third-party", "first-party"):
            party = name if not negated else ("first-party" if name == "third-party" else "third-party")
            trigger["load-type"] = [party]
        elif name == "domain" and not negated:
            included, excluded = domains(value)
            if included:
                trigger["if-domain"] = included
            if excluded:
                trigger["unless-domain"] = excluded
        elif name == "match-case" and not negated:
            trigger["url-filter-is-case-sensitive"] = True
        elif name == "document" and exception and not negated:
            whole_page = True
        elif name in NEUTRAL_OPTIONS:
            continue
        elif exception and name in COSMETIC_EXCEPTIONS:
            raise Skip("element hiding exception")
        else:
            raise Skip(f"option {name}")
    regex = pattern_to_regex(pattern)
    if whole_page:
        # Every load on a page whose own address matches is allowed.
        if types or negated_types or "if-domain" in trigger or "unless-domain" in trigger:
            raise Skip("document exception with other options")
        return [{"trigger": {"url-filter": ".*", "if-top-url": [regex]}, "action": {"type": "ignore-previous-rules"}}]
    names_types = bool(types or negated_types)
    if negated_types:
        types = (types or ALL_TYPES) - negated_types
    types -= IGNORED_TYPES
    if names_types and not types:
        raise Skip("plug-in requests only")
    action = {"type": "ignore-previous-rules" if exception else "block"}
    trigger = {"url-filter": regex, **trigger}
    rules = []
    frames = "subdocument" in types
    others = sorted({TYPES[t] for t in types if t != "subdocument"})
    if others:
        rules.append({"trigger": {**trigger, "resource-type": others}, "action": action})
    if frames:
        rules.append({"trigger": {**trigger, "resource-type": ["document"], "load-context": ["child-frame"]},
                      "action": action})
    if not types:
        rules.append({"trigger": trigger, "action": action})
    return rules


def header(lines, key):
    for line in lines:
        if line.startswith(f"! {key}:"):
            return line.split(":", 1)[1].strip()
    return "unknown"


def main(argv):
    if len(argv) < 3:
        sys.stderr.write(__doc__)
        return 64
    output, lists = argv[1], argv[2:]
    filters, skipped = [], {}
    for path in lists:
        with open(path, encoding="utf-8") as handle:
            lines = [line.strip() for line in handle]
        print(f"{header(lines, 'Title')} version {header(lines, 'Version')}: {path}")
        for line in lines:
            if not line or line.startswith("!") or line.startswith("[") or COSMETIC.search(line):
                continue
            filters.append(line)
    # A $badfilter line cancels the filter it names without that option.
    bad = set()
    for line in filters:
        pattern, options = split_options(line)
        if "badfilter" in (o.lower() for o in options):
            kept = [o for o in options if o.lower() != "badfilter"]
            bad.add(pattern + ("$" + ",".join(kept) if kept else ""))
    blocks, exceptions, seen = [], [], set()
    for line in filters:
        if line in bad or "badfilter" in line.lower().split("$")[-1].split(","):
            continue
        try:
            rules = convert(line)
        except Skip as reason:
            skipped[str(reason)] = skipped.get(str(reason), 0) + 1
            continue
        for rule in rules:
            key = json.dumps(rule, sort_keys=True)
            if key in seen:
                continue
            seen.add(key)
            (exceptions if rule["action"]["type"] == "ignore-previous-rules" else blocks).append(rule)
    rules = blocks + exceptions
    if len(rules) > WEBKIT_MAX_RULES:
        sys.stderr.write(f"{len(rules)} rules is over WebKit's limit of {WEBKIT_MAX_RULES} per list\n")
        return 1
    with open(output, "w", encoding="utf-8") as handle:
        json.dump(rules, handle, separators=(",", ":"))
    print(f"{len(blocks)} block and {len(exceptions)} exception rules ({len(rules)} of WebKit's {WEBKIT_MAX_RULES})")
    for reason, count in sorted(skipped.items(), key=lambda item: -item[1]):
        print(f"  left out {count}: {reason}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
