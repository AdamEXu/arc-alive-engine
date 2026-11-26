"""Parser for the Objective-C declarations in spec/arccore-interface.md."""
import re
from dataclasses import dataclass, field

TAG_RE = re.compile(r'^\[([^\]]*)\]\s*(.*)$')


def strip_comments(s):
    return re.sub(r'/\*.*?\*/', '', s)


@dataclass
class Param:
    keyword: str
    type: str
    name: str


@dataclass
class Method:
    is_class: bool
    ret: str
    params: list
    selector: str
    tag: str
    raw: str
    comment: str = ''

    @property
    def is_init_family(self):
        return (not self.is_class and re.match(r'^init($|[A-Z:])', self.selector) is not None)


@dataclass
class Property:
    attrs: list
    type: str
    name: str
    tag: str
    raw: str
    comment: str = ''

    @property
    def readonly(self):
        return 'readonly' in self.attrs

    @property
    def getter(self):
        for a in self.attrs:
            if a.startswith('getter='):
                return a.split('=', 1)[1]
        return self.name


@dataclass
class Decl:
    kind: str  # 'class' or 'protocol'
    name: str
    area: str
    status: str = ''
    conforms_nsobject: bool = True
    properties: list = field(default_factory=list)
    methods: list = field(default_factory=list)
    optional_methods: set = field(default_factory=set)


def norm_type(t):
    t = strip_comments(t).strip()
    t = re.sub(r'\bnullable\s+', '', t)
    t = re.sub(r'\s+', ' ', t)
    t = t.replace(' *', '*').replace('*', ' *').replace('  ', ' ')
    t = re.sub(r'\s+\*', ' *', t).strip()
    return t


def split_top(s, ch):
    out, depth, cur = [], 0, ''
    for c in s:
        if c in '([<':
            depth += 1
        elif c in ')]>':
            depth -= 1
        if c == ch and depth == 0:
            out.append(cur)
            cur = ''
        else:
            cur += c
    out.append(cur)
    return out


def parse_type_paren(s, i):
    assert s[i] == '('
    depth = 0
    for j in range(i, len(s)):
        if s[j] == '(':
            depth += 1
        elif s[j] == ')':
            depth -= 1
            if depth == 0:
                return s[i + 1:j], j + 1
    raise ValueError(s)


def parse_method(text, tag):
    raw = text
    comment = ''
    m = re.search(r';\s*//(.*)$', text)
    if m:
        comment = m.group(1).strip()
    body = text.split(';')[0] if ';' in text else text
    body = re.sub(r';\s*//.*$', '', text).rstrip(';').strip()
    body = body.rstrip(';').strip()
    is_class = body.startswith('+')
    i = body.index('(')
    ret, i = parse_type_paren(body, i)
    rest = body[i:].strip()
    params = []
    if ':' not in rest:
        sel = rest.strip()
        return Method(is_class, norm_type(ret), [], sel, tag, raw, comment)
    pos = 0
    sel_parts = []
    while pos < len(rest):
        m = re.match(r'\s*(\w*):', rest[pos:])
        if not m:
            break
        kw = m.group(1)
        pos += m.end()
        while rest[pos] == ' ':
            pos += 1
        ptype, pos = parse_type_paren(rest, pos)
        m2 = re.match(r'\s*(\w+)', rest[pos:])
        pname = m2.group(1)
        pos += m2.end()
        params.append(Param(kw, norm_type(ptype), pname))
        sel_parts.append(kw + ':')
    return Method(is_class, norm_type(ret), params, ''.join(sel_parts), tag, raw, comment)


def parse_property(text, tag):
    comment = ''
    m = re.search(r';\s*//(.*)$', text)
    if m:
        comment = m.group(1).strip()
    body = re.sub(r';\s*//.*$', '', text).rstrip(';').strip()
    m = re.match(r'@property\s*\(([^)]*)\)\s*(.*)$', body)
    attrs = [a.strip() for a in strip_comments(m.group(1)).split(',') if a.strip()]
    decl = m.group(2).strip()
    m2 = re.match(r'^(.*?)(\w+)$', decl)
    return Property(attrs, norm_type(m2.group(1)), m2.group(2), tag, text, comment)



def canonical_block(block):
    """Keeps only blocks that are one plain class or protocol declaration.
    Illustrative fragments (bare methods, categories, several declarations in
    one block) restate canonical declarations elsewhere in the spec."""
    meaningful = [b.strip() for b in block if b.strip()]
    if not meaningful:
        return False
    starts = [b for b in meaningful if b.startswith(('@interface', '@protocol'))]
    if len(starts) != 1 or not meaningful[0].startswith(('@interface', '@protocol')):
        return False
    head = starts[0]
    if head.startswith('@interface'):
        rest = head[len('@interface'):].strip()
        rest = re.sub(r'/\*.*?\*/', '', rest).strip()
        if '(' in rest.split(':')[0]:
            return False
    return True


def parse_spec(path):
    text = open(path).read()
    decls = []
    area = ''
    lines = text.splitlines()
    i = 0
    status = ''
    heading_nsobject = True
    while i < len(lines):
        line = lines[i]
        if line.startswith('## '):
            area = line[3:].strip()
        if line.startswith('#### '):
            heading_nsobject = '<NSObject>' in line
            status = ''
        if line.startswith('- Status:'):
            status = line[len('- Status:'):].strip()
        if line.strip() == '```objc':
            j = i + 1
            block = []
            while lines[j].strip() != '```':
                block.append(lines[j])
                j += 1
            if canonical_block(block):
                decls.append(parse_block(block, area, status, heading_nsobject))
            i = j
        i += 1
    return decls


def parse_block(block, area, status, heading_nsobject):
    decl = None
    optional = False
    for line in block:
        s = line.strip()
        if not s:
            continue
        if s.startswith('@interface'):
            name = s.split()[1]
            decl = Decl('class', name, area, status)
            continue
        if s.startswith('@protocol'):
            name = s.split()[1]
            decl = Decl('protocol', name, area, status, heading_nsobject)
            continue
        if s == '@required':
            optional = False
            continue
        if s == '@optional':
            optional = True
            continue
        if s == '@end':
            continue
        tag = ''
        m = TAG_RE.match(s)
        if m:
            tag, s = m.group(1), m.group(2)
        if tag == 'internal':
            continue
        if s.startswith('@property'):
            decl.properties.append(parse_property(s, tag))
        elif s.startswith('-') or s.startswith('+'):
            meth = parse_method(s, tag)
            decl.methods.append(meth)
            if optional:
                decl.optional_methods.add(meth.selector)
        else:
            raise ValueError('unparsed: ' + s)
    return decl
