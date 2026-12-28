#!/usr/bin/env python3
"""Print the parts of a Dockerfile that building one target stage reads, for ci/stage-key.sh.

    python3 ci/stage_dockerfile.py DOCKERFILE TARGET

That is the parser directives, every global ARG, and every stage the target reaches through FROM,
`--from=` and `from=` (mounts), in file order, without comment lines. A variable in a stage name
(`pgo-${PGO}`) reaches every stage the name could mean. Anything this does not fully understand
(a heredoc, ONBUILD, an unknown instruction, an unresolvable reference, ...) prints the whole file
instead, so the key can only be too sensitive, never blind.
"""
import re
import sys

INSTRUCTIONS = {"ADD", "ARG", "CMD", "COPY", "ENTRYPOINT", "ENV", "EXPOSE", "FROM", "HEALTHCHECK", "LABEL",
                "MAINTAINER", "RUN", "SHELL", "STOPSIGNAL", "USER", "VOLUME", "WORKDIR"}
DIRECTIVE = re.compile(r"#\s*([A-Za-z]+)\s*=\s*(.*?)\s*")
VARIABLE = re.compile(r"\$(?:\{(\w+)\}|(\w+))")
REFERENCE = re.compile(r"(?:--from=|\bfrom=)([^\s,]+)")


class Unexpected(Exception):
    pass


def instructions(text):
    """(parser directives, [(keyword, the instruction joined, its lines)])."""
    lines = text.split("\n")
    directives = []
    while lines and (match := DIRECTIVE.fullmatch(lines[0])):
        if match[1].lower() == "escape" and match[2] != "\\":
            raise Unexpected("another escape character")
        directives.append(lines.pop(0))
    found, held = [], []
    for line in lines:
        bare = line.strip()
        if not bare or bare.startswith("#"):
            continue
        if "<<" in line:
            raise Unexpected("a heredoc, or something that looks like one")
        held.append(line.rstrip())
        if held[-1].endswith("\\"):
            continue
        joined = " ".join(part.removesuffix("\\") for part in held)
        keyword = joined.split()[0].upper()
        if keyword not in INSTRUCTIONS:
            raise Unexpected(f"instruction {keyword}")
        found.append((keyword, joined, held))
        held = []
    if held:
        raise Unexpected("a continuation that runs off the end")
    return directives, found


def reached(reference, names, args):
    """The indexes of the stages `reference` can name; none for an image or a named context."""
    reference = reference.strip("\"'")
    if reference.isdigit():
        if int(reference) >= len(names):
            raise Unexpected(f"no stage {reference}")
        return {int(reference)}
    if "$" not in reference:
        return {i for i, name in enumerate(names) if name == reference.lower()}
    literals = VARIABLE.sub("\0", reference)
    if "$" in literals:
        raise Unexpected(f"a variable expression in {reference}")
    if not literals.strip("\0"):
        # The whole name is variables: their defaults say what it is.
        def default(match):
            name = match[1] or match[2]
            if name not in args:
                raise Unexpected(f"no default for {name}")
            return args[name]
        value = VARIABLE.sub(default, reference).lower()
        if "$" in value:
            raise Unexpected(f"nested variables in {reference}")
        return {i for i, name in enumerate(names) if name == value}
    literals = literals.lower()
    pattern = ".*".join(re.escape(part) for part in literals.split("\0"))
    hits = {i for i, name in enumerate(names) if name and re.fullmatch(pattern, name)}
    # A tag, a registry or a digest cannot be part of a stage name.
    if not hits and not re.search(r"[/:@]", literals):
        raise Unexpected(f"{reference} names no stage")
    return hits


def relevant(text, target):
    directives, found = instructions(text)
    global_args, args, stages = [], {}, []
    for keyword, joined, lines in found:
        if keyword == "FROM":
            words = [w for w in joined.split()[1:] if not w.startswith("--")]
            if len(words) == 1:
                base, name = words[0], ""
            elif len(words) == 3 and words[1].upper() == "AS":
                base, name = words[0], words[2].lower()
            else:
                raise Unexpected(f"cannot read: {joined}")
            stages.append({"name": name, "refs": [base], "lines": list(lines)})
        elif not stages:
            if keyword != "ARG":
                raise Unexpected(f"{keyword} before the first FROM")
            global_args += lines
            for word in joined.split()[1:]:
                key, equals, value = word.partition("=")
                if equals:
                    args[key] = value.strip("\"'")
        else:
            stages[-1]["lines"] += lines
        if stages:
            stages[-1]["refs"] += REFERENCE.findall(joined)
    names = [s["name"] for s in stages]
    if len([n for n in names if n]) != len({n for n in names if n}):
        raise Unexpected("two stages with one name")
    if target.lower() not in names:
        raise Unexpected(f"no stage {target}")
    wanted, todo = set(), [names.index(target.lower())]
    while todo:
        index = todo.pop()
        if index in wanted:
            continue
        wanted.add(index)
        for reference in stages[index]["refs"]:
            todo += reached(reference, names, args)
    out = directives + global_args
    for index in sorted(wanted):
        out += stages[index]["lines"]
    return "\n".join(out) + "\n"


def main(argv):
    path, target = argv
    with open(path, encoding="utf-8") as f:
        text = f.read()
    try:
        out = relevant(text, target)
    except Exception as exc:  # whatever went wrong, hashing everything is safe
        print(f"stage_dockerfile.py: {exc}; hashing the whole {path}", file=sys.stderr)
        out = text
    sys.stdout.write(out)


if __name__ == "__main__":
    main(sys.argv[1:])
