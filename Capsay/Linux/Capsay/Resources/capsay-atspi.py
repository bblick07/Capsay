#!/usr/bin/env python3
# Capsay's window on the accessibility tree (AT-SPI). Answers one JSON request per line on stdin
# with one JSON line on stdout. Nothing it reads leaves this computer, and nothing is written down.
import json, os, sys, time
import gi
gi.require_version("Atspi", "2.0")
from gi.repository import Atspi, GLib, Gio

Atspi.init()

def enable_accessibility():
    # Chromium and Electron only build their tree when this flag is on.
    try:
        bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
        bus.call_sync("org.a11y.Bus", "/org/a11y/bus", "org.freedesktop.DBus.Properties", "Set",
                      GLib.Variant("(ssv)", ("org.a11y.Status", "IsEnabled", GLib.Variant("b", True))),
                      None, Gio.DBusCallFlags.NONE, 500, None)
    except Exception:
        pass

enable_accessibility()

table, next_id = {}, [1]

def put(acc):
    if len(table) > 30000:
        table.clear()
    i = next_id[0]
    next_id[0] += 1
    table[i] = acc
    return i

def get(i):
    acc = table.get(int(i))
    if acc is None:
        raise LookupError("gone")
    return acc

ROLES = {
    "push button": "button", "toggle button": "button", "push button menu": "button", "button": "button",
    "link": "link", "entry": "edit", "password text": "edit", "spin button": "edit", "combo box": "combo box",
    "menu item": "menuitem", "check menu item": "menuitem", "radio menu item": "menuitem",
    "check box": "checkbox", "switch": "checkbox", "radio button": "radiobutton", "page tab": "tabitem",
    "list item": "listitem", "tree item": "treeitem", "table cell": "dataitem", "document web": "document",
    "document frame": "document", "label": "text", "static": "text", "paragraph": "text", "heading": "text",
    "caption": "text",
}

def has(acc, state):
    try:
        return acc.get_state_set().contains(state)
    except Exception:
        return False

def role(acc):
    try:
        name = acc.get_role_name()
    except Exception:
        return ""
    if name == "text":
        return "edit" if has(acc, Atspi.StateType.EDITABLE) else "text"
    return ROLES.get(name, name)

def box(acc):
    try:
        r = acc.get_extents(Atspi.CoordType.SCREEN)
        return [r.x, r.y, r.width, r.height]
    except Exception:
        return [0, 0, 0, 0]

def text_of(acc, limit=400):
    try:
        t = acc.get_text_iface()
        if t is None:
            return None
        n = t.get_character_count()
        return t.get_text(0, min(n, limit)) if n > 0 else ""
    except Exception:
        return None

def url_of(acc):
    try:
        link = acc.get_hyperlink()
        if link:
            uri = link.get_uri(0)
            if uri:
                return uri
    except Exception:
        pass
    return None

def pid_of(acc):
    try:
        return acc.get_process_id()
    except Exception:
        return 0

def children(acc):
    try:
        n = min(acc.get_child_count(), 2000)
    except Exception:
        return []
    out = []
    for i in range(n):
        try:
            c = acc.get_child_at_index(i)
            if c is not None:
                out.append(c)
        except Exception:
            pass
    return out

# Which window is in front and what has the keyboard, kept up to date from AT-SPI's events.
last = {"frame": None, "focus": None}

def on_activate(event):
    last["frame"] = event.source

def on_focus(event):
    if event.detail1:
        last["focus"] = event.source

listeners = []
for kind, fn in (("window:activate", on_activate), ("object:state-changed:focused", on_focus)):
    l = Atspi.EventListener.new(fn)
    l.register(kind)
    listeners.append(l)

def frames():
    desktop = Atspi.get_desktop(0)
    for app in children(desktop):
        for f in children(app):
            yield app, f

def active_frame():
    f = last["frame"]
    if f is not None and has(f, Atspi.StateType.ACTIVE):
        return f
    for _, f in frames():
        if has(f, Atspi.StateType.ACTIVE):
            last["frame"] = f
            return f
    return None

def describe(f):
    app = None
    try:
        app = f.get_application()
    except Exception:
        pass
    return {"id": put(f), "pid": pid_of(f), "title": f.get_name() or "", "app": (app.get_name() if app else "") or "", "box": box(f)}

def m_active(a):
    f = active_frame()
    return describe(f) if f is not None else None

def m_frame(a):
    pid, title = int(a.get("pid", 0)), a.get("title", "")
    best, score = None, -1
    for app, f in frames():
        if pid_of(app) != pid:
            continue
        s = (2 if title and (f.get_name() or "") == title else 0) + (1 if has(f, Atspi.StateType.ACTIVE) else 0)
        if s > score:
            best, score = f, s
    return describe(best) if best is not None else None

CLICKABLE = {"button", "link", "edit", "menuitem", "checkbox", "radiobutton", "combo box", "tabitem", "listitem", "treeitem", "dataitem"}

def walk(root, limit, deadline, keep_hidden):
    stack, seen = [(root, False)], 0
    while stack and seen < limit and time.monotonic() < deadline:
        acc, in_web = stack.pop()
        seen += 1
        if not keep_hidden and acc is not root and not has(acc, Atspi.StateType.VISIBLE):
            continue
        r = role(acc)
        here_web = in_web or r == "document"
        yield acc, r, here_web
        stack.extend((c, here_web) for c in reversed(children(acc)))

def labels(acc, r, password):
    out = []
    try:
        name = (acc.get_name() or "").strip()
    except Exception:
        name = ""
    if name:
        out.append(name)
    try:
        d = (acc.get_description() or "").strip()
        if d and d != name:
            out.append(d)
    except Exception:
        pass
    if not out and r in ("edit", "combo box"):
        out.append("password field" if password else "text field")
    return out

def node(acc, r, in_web, order, want_url, extra):
    password = (acc.get_role_name() == "password text") if r == "edit" else False
    ls = labels(acc, r, password)
    if not ls:
        return None
    n = {"id": put(acc), "role": r, "labels": ls, "box": box(acc), "web": in_web, "order": order}
    if want_url and r == "link":
        n["url"] = url_of(acc)
    if extra:
        n["password"] = password
        n["focused"] = has(acc, Atspi.StateType.FOCUSED)
        if r in ("edit", "combo box") and not password:
            v = text_of(acc, 60)
            if v:
                n["value"] = " ".join(v.split())
        elif r == "link":
            n["url"] = url_of(acc)
    return n

def m_collect(a):
    root = get(a["frame"])
    nodes, web, order = [], False, 0
    for acc, r, in_web in walk(root, 15000, time.monotonic() + 4, True):
        order += 1
        if r == "document":
            web = True
        if r not in CLICKABLE or not has(acc, Atspi.StateType.SENSITIVE):
            continue
        n = node(acc, r, in_web, order, a.get("urls", False), False)
        if n:
            nodes.append(n)
    return {"nodes": nodes, "web": web}

def m_snap(a):
    root = get(a["frame"])
    fx, fy, fw, fh = box(root)
    shot = {"box": [fx, fy, fw, fh], "title": root.get_name() or "", "controls": [], "pieces": [], "below": False, "above": False, "url": ""}
    last_piece, order, web = "", 0, False
    doc, area = None, 0
    for acc, r, in_web in walk(root, 6000, time.monotonic() + 4, False):
        order += 1
        b = box(acc)
        if b[2] < 1 or b[3] < 1:
            continue
        if in_web and r != "document":
            if b[1] + b[3] > fy + fh + 10:
                shot["below"] = True
            if b[1] < fy - 10:
                shot["above"] = True
        if b[0] > fx + fw + 40 or b[0] + b[2] < fx - 40 or b[1] > fy + fh + 40 or b[1] + b[3] < fy - 40:
            continue
        if r == "document":
            web = True
            if b[2] * b[3] > area:
                doc, area = acc, b[2] * b[3]
            continue
        if r == "text":
            t = text_of(acc, 300)
            if t is None:
                t = acc.get_name() or ""
            t = " ".join(t.replace("￼", " ").split())
            if t and t != last_piece:
                shot["pieces"].append(t)
                last_piece = t
            continue
        if r not in CLICKABLE or not has(acc, Atspi.StateType.SENSITIVE):
            continue
        n = node(acc, r, in_web, order, True, True)
        if n:
            shot["controls"].append(n)
    shot["url"] = page_url(root, doc)  # the document was seen on the way: no second walk
    shot["webpage"] = web
    return shot

def document(root):
    best, area = None, 0
    for acc, r, _ in walk(root, 3000, time.monotonic() + 2, False):
        if r == "document":
            b = box(acc)
            if b[2] * b[3] > area:
                best, area = acc, b[2] * b[3]
    return best

def doc_url(doc):
    for key in ("DocURL", "URI", "URL"):
        try:
            v = doc.get_document_attribute_value(key)
            if v and "://" in v:
                return v
        except Exception:
            pass
    return ""

def m_docurl(a):
    doc = document(get(a["frame"]))
    return doc_url(doc) if doc is not None else ""

def m_inpage(a):
    acc = last["focus"]
    if acc is None or not has(acc, Atspi.StateType.FOCUSED) or role(acc) != "edit":
        return False
    for _ in range(60):
        try:
            acc = acc.get_parent()
        except Exception:
            return False
        if acc is None:
            return False
        if role(acc) == "document":
            return True
    return False

# The calculator line with the cursor, by the name Desmos gives it: "Expression 2: y equals 5 x".
def m_graphline(a):
    return (last["focus"].get_name() or "") if m_inpage(a) else ""

def m_graphlines(a):
    out = []
    for acc, r, in_web in walk(get(a["frame"]), 8000, time.monotonic() + 2, True):
        if in_web and r == "edit":
            name = acc.get_name() or ""
            if any(c.isdigit() for c in name[:32]):
                out.append({"id": put(acc), "name": name})
    return out

def m_url(a):
    root = get(a["frame"])
    return page_url(root, document(root))

# The page's address, from the document when it says, else from the address bar.
def page_url(root, doc):
    v = doc_url(doc) if doc is not None else ""
    if v:
        return v
    for acc, r, _ in walk(root, 1500, time.monotonic() + 1, False):
        if r != "edit":
            continue
        name = (acc.get_name() or "").lower()
        if any(w in name for w in ("address", "url", "search or enter", "enter address")):
            v = (text_of(acc, 500) or "").strip()
            if v and " " not in v:
                return v if "://" in v else "https://" + v
    return ""

def m_page(a):
    root = get(a["frame"])
    page = document(root)
    doc = page or root
    pieces = []
    whole = a.get("whole")
    for acc, r, _ in walk(doc, 30000 if whole else 8000, time.monotonic() + (9 if whole else 4), True):
        if r == "edit" and acc.get_role_name() == "password text":
            continue
        t = text_of(acc, 2000)
        if t:
            for part in t.split("￼"):
                part = " ".join(part.split())
                if part:
                    pieces.append(part)
        elif r == "text":
            name = (acc.get_name() or "").strip()
            if name:
                pieces.append(name)
    return {"pieces": pieces, "url": page_url(root, page)}

def m_invoke(a):
    acc = get(a["id"])
    try:
        n = acc.get_n_actions()
        names = [(acc.get_action_name(i) or "").lower() for i in range(n)]
        for wanted in ("click", "press", "jump", "activate", "toggle", "select", "open", "expand or contract"):
            if wanted in names:
                return bool(acc.do_action(names.index(wanted)))
        if n > 0:
            return bool(acc.do_action(0))
    except Exception:
        pass
    try:
        parent = acc.get_parent()
        if parent is not None and parent.get_selection_iface() is not None:
            return bool(parent.select_child(acc.get_index_in_parent()))
    except Exception:
        pass
    return False

def m_focus(a):
    acc = get(a["id"])
    try:
        acc.grab_focus()
    except Exception:
        return False
    time.sleep(0.03)
    return has(acc, Atspi.StateType.FOCUSED)

def m_settext(a):
    acc = get(a["id"])
    try:
        if acc.get_editable_text_iface() is None:
            return False
        acc.set_text_contents(a["text"])
        return (text_of(acc, len(a["text"]) + 10) or "") == a["text"]
    except Exception:
        return False

def m_extents(a):
    return box(get(a["id"]))

def m_scrollto(a):
    try:
        return bool(get(a["id"]).scroll_to(Atspi.ScrollType.ANYWHERE))
    except Exception:
        return False

def m_focused(a):
    f = last["focus"]
    if f is None or not has(f, Atspi.StateType.FOCUSED):
        return {"role": None, "password": False}
    return {"role": role(f), "password": f.get_role_name() == "password text", "name": (f.get_name() or "").strip()}

def m_before(a):
    f = last["focus"]
    if f is None or not has(f, Atspi.StateType.FOCUSED) or f.get_role_name() == "password text":
        return {"kind": "unknown"}
    try:
        t = f.get_text_iface()
        if t is None:
            return {"kind": "unknown"}
        caret = t.get_caret_offset()
        if caret <= 0:
            return {"kind": "start"}
        return {"kind": "text", "text": t.get_text(max(0, caret - 2), caret)}
    except Exception:
        return {"kind": "unknown"}

def m_at(a):
    x, y = int(a["x"]), int(a["y"])
    for _, f in frames():
        b = box(f)
        if not (b[0] <= x < b[0] + b[2] and b[1] <= y < b[1] + b[3]) or not has(f, Atspi.StateType.SHOWING):
            continue
        acc = f
        for _ in range(40):
            try:
                inner = acc.get_accessible_at_point(x, y, Atspi.CoordType.SCREEN)
            except Exception:
                inner = None
            if inner is None or inner == acc:
                break
            acc = inner
        for t in (acc.get_name(), acc.get_description()):
            if t and t.strip():
                return t.strip()[:80]
    return None

def m_tabs(a):
    root = get(a["frame"])
    out = []
    for acc, r, in_web in walk(root, 3000, time.monotonic() + 2, True):
        if r == "tabitem" and not in_web:
            out.append({"id": put(acc), "name": acc.get_name() or "", "selected": has(acc, Atspi.StateType.SELECTED)})
    return out

def m_address(a):
    root = get(a["frame"])
    for acc, r, in_web in walk(root, 1500, time.monotonic() + 1.5, False):
        if r == "edit" and not in_web:
            v = (text_of(acc, 500) or "").strip()
            if v and " " not in v and "." in v:
                return {"id": put(acc), "value": v}
    return None

METHODS = {k[2:]: v for k, v in globals().items() if k.startswith("m_")}

def handle(channel, condition):
    line = sys.stdin.readline()
    if not line:
        loop.quit()
        return False
    try:
        request = json.loads(line)
        reply = {"id": request.get("id"), "r": METHODS[request["m"]](request.get("a") or {})}
    except Exception as e:
        reply = {"id": request.get("id") if isinstance(request, dict) else None, "e": str(e)}
    sys.stdout.write(json.dumps(reply) + "\n")
    sys.stdout.flush()
    return True

loop = GLib.MainLoop()
GLib.io_add_watch(GLib.IOChannel.unix_new(sys.stdin.fileno()), GLib.PRIORITY_DEFAULT, GLib.IO_IN | GLib.IO_HUP, handle)
sys.stdout.write(json.dumps({"ready": True}) + "\n")
sys.stdout.flush()
loop.run()
