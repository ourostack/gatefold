# Probe only (probe/rotate-frames-casts): which dynamic casts SwiftUI's animatable attributes make in a turn.
# Loaded by `lldb -p <app pid> -o "command script import <this>"` once the test asks for a turn: a breakpoint on
# swift_dynamicCast notes each call's caller, source type and target type and lets the app run on; after the turn it
# names every distinct pair whose caller is SwiftUI's AnimatableAttributeHelper (and the 20 commonest others), and
# detaches. On arm64, swift_dynamicCast(dest, src, srcType, targetType, flags): x2 the source's metadata, x3 the target's.
import lldb, time, collections, os
seen = collections.Counter(); first = {}; dyn = {}
def on_cast(frame, bp_loc, extra, internal_dict):
    t = frame.GetThread(); lr = frame.FindRegister('lr').GetValueAsUnsigned(); x2 = frame.FindRegister('x2').GetValueAsUnsigned(); x3 = frame.FindRegister('x3').GetValueAsUnsigned()
    k = (lr, x2, x3); seen[k] += 1
    if k not in first:
        first[k] = (len(first), t.GetIndexID() == 1)
        # For SwiftUI's animatable casts, the value's own type too: the source may be an existential (`Any`).
        if 'Animatable' in (frame.GetThread().GetProcess().GetTarget().ResolveLoadAddress(lr).GetSymbol().GetName() or ''):
            # An opaque existential's box keeps the value's metadata after its three-word buffer.
            x1 = frame.FindRegister('x1').GetValueAsUnsigned(); err = lldb.SBError()
            p = frame.GetThread().GetProcess().ReadPointerFromMemory(x1 + 24, err)
            dyn[k] = p if err.Success() else 0
    return False
errs = []
def name(frame, addr):
    # swift_getTypeName(metadata, qualified) returns {const char *, length} in x0 and x1.
    opts = lldb.SBExpressionOptions(); opts.SetLanguage(lldb.eLanguageTypeObjC_plus_plus); opts.SetTimeoutInMicroSeconds(5000000)
    v = frame.EvaluateExpression('struct TNP { const char *d; unsigned long n; }; ((TNP (*)(void *, bool))swift_getTypeName)((void *)%d, true).d' % addr, opts)
    s = v.GetSummary() if v.IsValid() and v.GetError().Success() else None
    if s: return s.strip('"')
    if len(errs) < 3: errs.append(str(v.GetError()))
    return lldb.debugger.GetSelectedTarget().ResolveLoadAddress(addr).GetSymbol().GetName() or hex(addr)
ext = collections.Counter(); extfirst = {}
def on_ext(frame, bp_loc, extra, internal_dict):
    # tryCastToExtendedExistential(dest, destType, src, srcType, ...): x1 the target, x3 the source. Only casts to a
    # constrained existential (`any P<X>`) reach it, so the app runs at speed between the few stops.
    t = frame.GetThread(); x1 = frame.FindRegister('x1').GetValueAsUnsigned(); x3 = frame.FindRegister('x3').GetValueAsUnsigned()
    k = (x3, x1); ext[k] += 1
    if k not in extfirst:
        who = []
        for i in range(1, min(t.GetNumFrames(), 12)):
            n = t.GetFrameAtIndex(i).GetFunctionName() or ''
            if 'swift_dynamicCast' in n or 'tryCast' in n or 'DynamicCast' in n: continue
            who.append(n[:80])
            if len(who) == 2: break
        extfirst[k] = (len(extfirst), time.time(), t.GetIndexID() == 1, ' <- '.join(who))
    return False
def mangled(frame, addr):
    opts = lldb.SBExpressionOptions(); opts.SetLanguage(lldb.eLanguageTypeObjC_plus_plus); opts.SetTimeoutInMicroSeconds(5000000)
    v = frame.EvaluateExpression('struct TNP { const char *d; unsigned long n; }; ((TNP (*)(void *))swift_getMangledTypeName)((void *)%d).d' % addr, opts)
    s = v.GetSummary() if v.IsValid() and v.GetError().Success() else None
    return s.strip('"') if s else '?'
def ext_census(debugger, target, process, out):
    bp = target.BreakpointCreateByRegex('tryCastToExtendedExistential')
    bp.SetScriptCallbackFunction(__name__ + '.on_ext'); bp.SetAutoContinue(False)
    # The regex also finds the lambdas inside it (callback_fn<tryCastToExtendedExistential...>), whose registers are not
    # its arguments (run 47606667881): keep only the function itself.
    kept = []
    for i in range(bp.GetNumLocations()):
        loc = bp.GetLocationAtIndex(i); n = loc.GetAddress().GetSymbol().GetName() or ''
        if n.startswith('tryCastToExtendedExistential('): kept.append(n[:60])
        else: loc.SetEnabled(False)
    with open(out, 'a') as f: f.write('extended-existential breakpoint locations %d, kept %d: %s\n' % (bp.GetNumLocations(), len(kept), kept))
    marker = os.environ.get('CASTS_READY')
    if marker: open(marker, 'w').write('ready\n')
    t0 = time.time()
    debugger.SetAsync(True); process.Continue()
    time.sleep(float(os.environ.get('CASTS_FOR', '5')))
    process.Stop(); time.sleep(1)
    debugger.SetAsync(False)
    target.BreakpointDelete(bp.GetID())
    frame = process.GetSelectedThread().GetFrameAtIndex(0)
    with open(out, 'a') as f:
        f.write('%d casts to a constrained existential, %d distinct (source, target)\n' % (sum(ext.values()), len(ext)))
        for k, (o, ts, main, who) in sorted(extfirst.items(), key=lambda kv: kv[1][0]):
            f.write('  #%d +%.2fs %s x%d  %s  ->  %s   [%s]\n' % (o, ts - t0, 'main' if main else 'bg', ext[k], name(frame, k[0]), name(frame, k[1]), who))
            f.write('      mangled %s  ->  %s\n' % (mangled(frame, k[0]), mangled(frame, k[1])))
        f.write(''.join('name error: %s\n' % e for e in errs))
    process.Detach()
def __lldb_init_module(debugger, internal_dict):
    target = debugger.GetSelectedTarget(); process = target.GetProcess()
    out = os.environ.get('CASTS_OUT', '/dev/stdout')
    if os.environ.get('CASTS_EXT'): return ext_census(debugger, target, process, out)
    bp = target.BreakpointCreateByName('swift_dynamicCast')
    bp.SetScriptCallbackFunction(__name__ + '.on_cast'); bp.SetAutoContinue(False)
    with open(out, 'a') as f: f.write('breakpoint locations %d\n' % bp.GetNumLocations())
    marker = os.environ.get('CASTS_READY')
    if marker: open(marker, 'w').write('ready\n')
    debugger.SetAsync(True); process.Continue()
    time.sleep(float(os.environ.get('CASTS_FOR', '5')))
    process.Stop(); time.sleep(1)
    debugger.SetAsync(False)
    target.BreakpointDelete(bp.GetID())
    frame = process.GetSelectedThread().GetFrameAtIndex(0)
    callers = collections.Counter()
    rows = []
    for k, c in seen.items():
        caller = target.ResolveLoadAddress(k[0]).GetSymbol().GetName() or hex(k[0])
        callers[caller] += c
        rows.append((first[k][0], c, caller, k))
    with open(out, 'a') as f:
        f.write('%d calls, %d distinct (caller, source, target)\n' % (sum(seen.values()), len(seen)))
        f.write('callers:\n' + ''.join('  %6d  %s\n' % (c, n[:160]) for n, c in callers.most_common(30)))
        anim = [r for r in sorted(rows) if 'Animatable' in r[2]]
        f.write('AnimatableAttribute pairs in first-seen order (%d):\n' % len(anim))
        for o, c, caller, k in anim:
            src = name(frame, k[1]); d = dyn.get(k) or 0
            val = (' (value %s)' % name(frame, d)) if d and (src == 'Any' or src.startswith('any ')) else ''
            f.write('  #%d x%d  %s%s  ->  %s   [%s]\n' % (o, c, src, val, name(frame, k[2]), caller[:90]))
    with open(out, 'a') as f: f.write(''.join('name error: %s\n' % e for e in errs))
    process.Detach()
