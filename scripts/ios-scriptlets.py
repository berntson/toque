#!/usr/bin/env python3
"""The scriptlet library as one file for the Safari extension, which may not run text as code: every
scriptlet, and one function that runs those a page calls. ios-scriptlets.py scriptlets.js OUT.js"""
import re, sys

code = open(sys.argv[1], encoding="utf-8").read()
names = sorted(set(re.findall(r"^(?:async )?function (s_\w+)\(", code, re.M)))
open(sys.argv[2], "w", encoding="utf-8").write("(() => {\n" + code + "\nconst all = { " + ", ".join(names) + " };\n"
    "Object.defineProperty(window, '__toqueRun', { configurable: true, value: (calls) => { for (const [name, args] of calls) { try { all[name](...args); } catch (e) {} } } });\n})();\n")
