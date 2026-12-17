"""Lake Name spelling in JSON manifests and package paths."""

def _codepoints(s):
    # Bazel Starlark indexes UTF-8 bytes. Its specified Java string hash for
    # one byte is that byte's value. Lean mangles Unicode scalar values.
    result = []
    remaining = 0
    value = 0
    for c in s.elems():
        b = hash(c)
        if remaining:
            value = value * 64 + b % 64
            remaining -= 1
        elif b < 128:
            value = b
        elif b < 224:
            value, remaining = b % 32, 1
        elif b < 240:
            value, remaining = b % 16, 2
        else:
            value, remaining = b % 8, 3
        if not remaining:
            result.append(value)
    return result

def _between(n, low, high):
    return low <= n and n <= high

def _identifier(part):
    # Lean.isIdFirst / isIdRest in Init/Meta/Defs.lean.
    for i, n in enumerate(_codepoints(part)):
        if (_between(n, 65, 90) or _between(n, 97, 122) or n == 95 or
            (_between(n, 0x00c0, 0x017f) and n not in (0x00d7, 0x00f7)) or
            (_between(n, 0x0391, 0x03a9) and n not in (0x03a0, 0x03a3)) or
            (_between(n, 0x03b1, 0x03fb) and n != 0x03bb) or
            _between(n, 0x1f00, 0x1ffe) or _between(n, 0x2100, 0x214f) or _between(n, 0x1d49c, 0x1d59f)):
            continue
        if i and (_between(n, 48, 57) or n in (33, 39, 63, 0x2c7c) or
                  _between(n, 0x2080, 0x2089) or _between(n, 0x2090, 0x209c) or _between(n, 0x1d62, 0x1d6a)):
            continue
        return False
    return bool(part)

def _components(name):
    # Lake.stringToLegalOrSimpleName parses dotted names, including escaped
    # and numeric components. An invalid name is a single literal string.
    literal = ["«" + name + "»"]
    parts = []
    start = 0
    for _ in range(len(name) + 1):
        if name.startswith("«", start):
            end = name.find("»", start)
            if end == -1:
                return literal
            end += len("»")
            if end < len(name) and name[end] != ".":
                return literal
            part = name[start:end]
        else:
            end = name.find(".", start)
            if end == -1:
                end = len(name)
            part = name[start:end]
            if part.isdigit():
                part = str(int(part))
            elif not _identifier(part):
                return literal
        parts.append(part)
        if end == len(name):
            return parts
        start = end + 1
    return literal

def _unquote(part):
    return part[len("«"):-len("»")] if part.startswith("«") else part

def lake_package_name(name):
    """The unescaped package name used in paths and by Lake query."""
    return ".".join([_unquote(part) for part in _components(name)])

def lake_manifest_name(name):
    """A valid Lean Name for the synthetic JSON manifest."""
    return ".".join(_components(name))

def lake_output_name(name):
    """Encode a package name as a single, distinct Bazel output component."""
    # Escape UTF-8 bytes, including '%' itself, so a literal escape in a
    # package name can never collide with the character it represents.
    digits = "0123456789ABCDEF"
    result = []
    for c in name.elems():
        if c in "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-":
            result.append(c)
        else:
            b = hash(c)
            result.append("%" + digits[b // 16] + digits[b % 16])
    return "".join(result)
