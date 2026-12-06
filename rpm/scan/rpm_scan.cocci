// Runtime PM get/put imbalance on the error path right after a get.
// Run through rpm_scan.sh (needs rpm_macros.h for scoped_guard()).
//
//   leak       pm_runtime_get_sync() failed and the error path (gotos
//              followed) returns without any put of the same device.
//   extra-put  pm_runtime_resume_and_get() failed, which leaves the count
//              unchanged, and the error path still puts. Puts of a device
//              this function got earlier, and puts inside a loop, count as
//              a normal unwind and are not reported.
//
// Known false positives, read every hit: a put under the same condition as
// the get, the same device spelled differently (dev vs priv->dev), a put
// done inside a helper.

// leak: pm_runtime_get_sync() keeps its ref on failure; error path never puts
@leak exists@
expression dev, ret;
identifier r;
type T;
position p;
@@
(
ret = pm_runtime_get_sync@p(dev);
|
T r = pm_runtime_get_sync@p(dev);
)
if (\(ret < 0\|ret\|r < 0\|r\))
{
  ... when != \(pm_runtime_put\|pm_runtime_put_noidle\|pm_runtime_put_sync\|pm_runtime_put_autosuspend\|pm_runtime_put_sync_autosuspend\|pm_runtime_put_sync_suspend\|pm_runtime_put_sync_noidle\)(dev)
      when != \(ret = ...\|r = ...\)
  return ...;
}

@script:python depends on leak@
p << leak.p;
@@
print(f"{p[0].file}:{p[0].line}: leak: pm_runtime_get_sync() failure path returns without a put")

// extra-put: pm_runtime_resume_and_get() leaves the count unchanged on failure.
// A put of another device that this function got earlier is a normal unwind,
// so remember every get per function first.
@initialize:python@
@@
GOT = {}
SEEN = set()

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

@script:python@
l << loops.l;
@@
SEEN.add(("loop", l[0].file, l[0].line))

@extra exists@
expression dev, ret, other;
identifier r;
type T;
identifier put =~ "^pm_runtime_put";
position p, q;
@@
(
ret = pm_runtime_resume_and_get@p(dev);
|
T r = pm_runtime_resume_and_get@p(dev);
)
if (\(ret < 0\|ret\|r < 0\|r\))
{
  ... when != \(ret = ...\|r = ...\)
  put@q(other);
  ...
  return ...;
}

@script:python depends on extra@
p << extra.p;
q << extra.q;
dev << extra.dev;
other << extra.other;
@@
got_before = any(line < int(p[0].line) and e == other
                 for line, e in GOT.get((p[0].file, p[0].current_element), []))
in_loop = ("loop", q[0].file, q[0].line) in SEEN
if (other == dev or not got_before) and not in_loop and (p[0].file, p[0].line, q[0].line) not in SEEN:
    SEEN.add((p[0].file, p[0].line, q[0].line))
    print(f"{p[0].file}:{p[0].line}: extra-put: put at line {q[0].line} after failed pm_runtime_resume_and_get()")
