// Runtime PM get/put imbalance on the error path right after a get.
// Run through rpm_scan.sh (needs rpm_macros.h for scoped_guard()). The get's
// result must go into a plain variable (ret = ..., int ret = ...).
//
//   leak          pm_runtime_get_sync() failed and the error path returns
//                 without a put
//   extra-put     pm_runtime_resume_and_get() failed and the error path
//                 still puts; a void enable callback bails out while its
//                 disable puts; a caller puts after a callee that already
//                 dropped the ref has failed
//   fall-through  the success path falls into an error label's put_noidle
//
// Read every hit. Cross-function checks only look within one file and lean
// on heuristics: state flags guarding enable/disable, a put under a
// different condition or in a loop can make a hit wrong, and a disable with
// its own early return hides a real imbalance.

// Rules run in file order: the collecting rules fill these tables before
// the reporting rules further down read them.
@initialize:python@
@@
GOT = {}             # (file, function) -> [(line, device)] of every get
ALIASED = set()      # (file, get line): error path puts another spelling
HELPER_PUT = set()   # (file, get line): error path calls a function that puts
PUTTERS = set()      # (file, function): every path puts some device
MAY_PUT = set()      # (file, function): some path puts some device
DISABLES = {}        # (file, enable fn) -> disable fn of the same ops pair
VOID_FN = set()      # (file, function): returns void
DROPS = set()        # (file, function): error return after dropping a ref it never got

import hashlib

def report(pos, kind, msg):
    """Print a hit; its id hashes file, function and kind (not the line, which drifts)."""
    hid = hashlib.sha1(f"{pos.file}:{pos.current_element}:{kind}".encode()).hexdigest()[:8]
    print(f"{hid} {pos.file}:{pos.line}: {pos.current_element}(): {kind}: {msg}")

def got_before(pos, dev):
    """Did this function get dev before pos?"""
    return any(line < int(pos.line) and e == dev
               for line, e in GOT.get((pos.file, pos.current_element), []))

def paired_disable(file, enable, puts=PUTTERS):
    """The disable that puts, if enable is a void callback paired with one.
    A void enable cannot report failure, so its disable runs anyway."""
    d = DISABLES.get((file, enable))
    if d and (file, d) in puts and (file, enable) in VOID_FN:
        return d

@gets@
identifier get =~ "^pm_runtime_(get|resume_and_get)";
expression e;
position g;
@@
get@g(e)

@script:python@
e << gets.e;
g << gets.g;
@@
GOT.setdefault((g[0].file, g[0].current_element), []).append((int(g[0].line), e))

// puts inside a loop unwind earlier iterations and skip the failed one
@loops@
identifier put =~ "^pm_runtime_put";
iterator I;
position l;
@@
(
for (...;...;...) { <+... put@l(...) ...+> }
|
while (...) { <+... put@l(...) ...+> }
|
I(...) { <+... put@l(...) ...+> }
)

// if (C) { get } ... if (C) { put }: spatch treats the two ifs as unrelated
@same_cond exists@
expression C, dev;
identifier put =~ "^pm_runtime_put";
position p;
@@
if (C) { <+... pm_runtime_get_sync@p(dev) ...+> }
...
if (C) { <+... put(dev) ...+> }

// put(dev) with no get(dev) before it drops the caller's ref; a failed
// get_sync after it only restores the count the caller still owns
@reget exists@
identifier f;
expression dev, e;
identifier put =~ "^pm_runtime_put";
identifier get =~ "^pm_runtime_(get|resume_and_get)";
position p;
@@
f(...) {
  ... when != get(dev)
  \(put(dev);\|e = put(dev);\)
  ...
  pm_runtime_get_sync@p(dev)
  ...
}

// Cross-function facts, collected per file.
// functions whose every path puts: a helper, or a disable callback
@putter@
identifier f, put =~ "^pm_runtime_put";
expression dev;
position p;
@@
f@p(...) {
  ... when strict
  put(dev);
  ...
}

@script:python@
f << putter.f;
p << putter.p;
@@
PUTTERS.add((p[0].file, f))

@may_put@
identifier f, put =~ "^pm_runtime_put";
position p;
@@
f@p(...) { <+... put(...) ...+> }

@script:python@
f << may_put.f;
p << may_put.p;
@@
MAY_PUT.add((p[0].file, f))

@void_fn@
identifier f;
position p;
@@
void f@p(...) { ... }

@script:python@
f << void_fn.f;
p << void_fn.p;
@@
VOID_FN.add((p[0].file, f))

// .xxx_enable = e and .xxx_disable = d in one ops initializer
@pair@
identifier s, e, d, fe =~ "enable$", fd =~ "disable$";
type T;
position p;
@@
T s@p = { .fe = e, .fd = d, };

@script:python@
fe << pair.fe;
fd << pair.fd;
e << pair.e;
d << pair.d;
p << pair.p;
@@
if fe[:-len("enable")] == fd[:-len("disable")]:
    DISABLES[(p[0].file, e)] = d

// put with no get before it, then an error return with no get after: the
// function fails with the ref of its caller already dropped
@drops exists@
identifier f, put =~ "^pm_runtime_put";
identifier get =~ "^pm_runtime_(get|resume_and_get)";
expression dev, e, rv;
position p;
@@
f@p(...) {
  ... when != get(dev)
  \(put(dev);\|e = put(dev);\)
  ... when != get(dev)
  return rv;
}

@script:python@
f << drops.f;
p << drops.p;
rv << drops.rv;
@@
if rv != "0":
    DROPS.add((p[0].file, f))

// a get_sync error path that calls a function which always puts
@hput exists@
expression dev;
identifier ret, h;
type T;
position p;
@@
(
ret = pm_runtime_get_sync@p(dev);
|
T ret = pm_runtime_get_sync@p(dev);
)
if (\(ret < 0\|ret\))
{
  ... when != ret = ...
  h(...);
  ...
  return ...;
}

@script:python@
p << hput.p;
h << hput.h;
@@
if (p[0].file, h) in PUTTERS:
    HELPER_PUT.add((p[0].file, p[0].line))

// An error path that puts after a failed get. After pm_runtime_get_sync()
// a put of another expression never got is the same device spelled
// differently (dev vs priv->dev). After pm_runtime_resume_and_get(), which
// leaves the count unchanged on failure, any put is extra-put unless it
// unwinds a device this function got earlier.
@fail_put exists@
expression dev, other;
identifier ret, put =~ "^pm_runtime_put";
identifier get = {pm_runtime_get_sync, pm_runtime_resume_and_get};
type T;
position p, q != loops.l;
@@
(
ret = get@p(dev);
|
T ret = get@p(dev);
)
if (\(ret < 0\|ret\))
{
  ... when != ret = ...
  put@q(other);
  ...
  return ...;
}

@script:python@
p << fail_put.p;
q << fail_put.q;
get << fail_put.get;
dev << fail_put.dev;
other << fail_put.other;
@@
if other != dev and got_before(p[0], other):
    pass  # normal unwind of an earlier get
elif get == "pm_runtime_get_sync":
    if other != dev:
        ALIASED.add((p[0].file, p[0].line))
else:
    report(p[0], "extra-put", f"put at line {q[0].line} after failed pm_runtime_resume_and_get()")

// leak: pm_runtime_get_sync() keeps its ref on failure; error path never puts
@leak exists@
expression dev;
identifier ret, put =~ "^pm_runtime_put";
type T;
position p != {same_cond.p, reget.p};
@@
(
ret = pm_runtime_get_sync@p(dev);
|
T ret = pm_runtime_get_sync@p(dev);
)
if (\(ret < 0\|ret\))
{
  ... when != put(dev)
      when != ret = ...
  return ...;
}

@script:python depends on leak@
p << leak.p;
@@
key = (p[0].file, p[0].line)
if (key not in ALIASED and key not in HELPER_PUT
        and not paired_disable(p[0].file, p[0].current_element)):
    report(p[0], "leak", f"pm_runtime_get_sync() failure path returns without a put")

// a probe that returns the result of get_sync keeps the ref when it fails
@probes@
identifier s, f;
@@
struct platform_driver s = { .probe = f, };

@probe_ret@
identifier probes.f;
expression dev;
position p;
@@
f(...) {
  <+... return pm_runtime_get_sync@p(dev); ...+>
}

@script:python@
p << probe_ret.p;
@@
report(p[0], "leak", f"probe returns pm_runtime_get_sync(), which keeps the ref on failure")

// success path falls into an error label that drops the ref just taken
@fallthrough exists@
expression dev;
identifier ret, l;
position p, q;
@@
ret = pm_runtime_resume_and_get@p(dev);
if (ret < 0) { ... }
...
l:
pm_runtime_put_noidle@q(dev);

@script:python@
p << fallthrough.p;
q << fallthrough.q;
@@
# shortcut: reads the source line above the label (SmPL "when != goto" did
# not exclude goto paths); return/goto there means no fall-through
lines = open(q[0].file).read().split("\n")
i = int(q[0].line) - 2
while i > 0 and (not lines[i].strip() or lines[i].strip().endswith(":")):
    i -= 1
if not lines[i].strip().startswith(("return", "goto")):
    report(p[0], "fall-through", f"success path reaches pm_runtime_put_noidle() at line {q[0].line}")

// a void enable that returns before its own get: the paired disable still puts
@en_early exists@
identifier e;
identifier get =~ "^pm_runtime_(get|resume_and_get)";
position r;
@@
void e(...) {
  ... when != get(...)
  return@r;
}

@script:python@
e << en_early.e;
r << en_early.r;
@@
d = paired_disable(r[0].file, e)
if d and (r[0].file, e) in GOT:
    report(r[0], "extra-put", f"{e}() returns before its get, {d}() still puts")

// a void enable whose resume_and_get fails: the paired disable still puts
@en_rag exists@
identifier e, ret;
expression dev;
position p;
@@
void e(...) {
  ...
(
  ret = pm_runtime_resume_and_get@p(dev);
  if (\(ret < 0\|ret\)) { ... return; }
|
  if (\(pm_runtime_resume_and_get@p(dev) < 0\|pm_runtime_resume_and_get@p(dev)\))
  { ... return; }
)
  ...
}

@script:python@
e << en_rag.e;
p << en_rag.p;
@@
d = paired_disable(p[0].file, e, MAY_PUT)  # a flag set before the get may let disable put
if d:
    report(p[0], "extra-put", f"{e}() returns on resume failure, {d}() still puts")

// the caller puts again after a callee that dropped the ref has failed
@caller_put exists@
identifier f, ret, put =~ "^pm_runtime_put";
expression dev;
position c, q;
@@
ret = f@c(...);
if (\(ret < 0\|ret\)) { ... put@q(dev); ... return ...; }

@script:python@
f << caller_put.f;
c << caller_put.c;
q << caller_put.q;
@@
if (c[0].file, f) in DROPS:
    report(c[0], "extra-put", f"{f}() can fail after dropping the ref, put again at line {q[0].line}")
