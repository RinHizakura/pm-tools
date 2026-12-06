// Runtime PM get/put imbalance on the error path right after a get.
// Run through rpm_scan.sh (needs rpm_macros.h for scoped_guard()). The get's
// result must go into a plain variable (ret = ..., int ret = ...).
//
//   leak       pm_runtime_get_sync() failed and the error path (gotos
//              followed) returns without any put of the same device. Not
//              reported: the get sits in if (C) and a later if (C) puts the
//              same device; the error path puts some other expression that
//              this function never got (taken to be the same device spelled
//              differently, e.g. dev vs priv->dev).
//   extra-put  pm_runtime_resume_and_get() failed, which leaves the count
//              unchanged, and the error path still puts. Puts of a device
//              this function got earlier, and puts inside a loop, count as
//              a normal unwind and are not reported.
//
// Known false positives, read every hit: a put under a different condition
// than the get, a put done inside a helper, a leak whose only put is in a
// loop (spatch also walks the path where the loop runs zero times; ignoring
// loop puts would hide unwinds that skip the failed element, e.g.
// qcom-ssc-block-bus).
// Known misses: a leak whose error path wrongly puts a device never got.

// Rules run in file order, so the helper rules below fill these tables
// before the fail_put and leak scripts read them.
@initialize:python@
@@
GOT = {}         # (file, function) -> [(line, device)] of every get
ALIASED = set()  # (file, get line): error path puts another spelling

def got_before(pos, dev):
    """Did this function get dev before pos?"""
    return any(line < int(pos.line) and e == dev
               for line, e in GOT.get((pos.file, pos.current_element), []))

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
    print(f"{p[0].file}:{p[0].line}: extra-put: put at line {q[0].line} after failed pm_runtime_resume_and_get()")

// leak: pm_runtime_get_sync() keeps its ref on failure; error path never puts
@leak exists@
expression dev;
identifier ret, put =~ "^pm_runtime_put";
type T;
position p != same_cond.p;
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
if (p[0].file, p[0].line) not in ALIASED:
    print(f"{p[0].file}:{p[0].line}: leak: pm_runtime_get_sync() failure path returns without a put")

