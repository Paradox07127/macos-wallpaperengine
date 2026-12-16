/// `host.floats`: 4 lanes per slot in stored units. `G`: 0 frametime, 1 runtime, 2 timeOfDay, 3-4 canvasSize,
/// 5-6 screenResolution, 7-8 cursor screen, 9-11 cursor world, 12 left button, 14 dt ms.
enum WPEParityScriptPrelude {
    static let source = #"""
    (function (host) {
    'use strict';
    const global = globalThis;
    const assetIndexOf = Function.prototype.call.bind(String.prototype.indexOf);
    const assetSlice = Function.prototype.call.bind(String.prototype.slice);
    const assetWellFormed = Function.prototype.call.bind(String.prototype.toWellFormed);
    let F = host.floats, I = host.integers, D = host.dirtyFlags, L = host.dirty;
    const G = host.globals, S = [], nativeFields = new WeakMap();
    const TO_RADIANS = Math.fround(0.017453292), TO_DEGREES = Math.fround(57.29578);
    host.rebind = function (f, i, d, l) { F = f; I = i; D = d; L = l; };
    function mark(s) { if (D[s] === 0) { D[s] = 1; L[++L[0]] = s; } }
    function read(s, type, angle) {
      if (s < 0) return undefined;
      const o = s * 4;
      switch (type) {
      case 0: return I[s];
      case 4: return angle ? Math.fround(F[o] * TO_DEGREES) : F[o];
      case 1: return new Vec2(F[o], F[o + 1]);
      case 2: {
        const k = angle ? TO_DEGREES : 1;
        return new Vec3(Math.fround(F[o] * k), Math.fround(F[o + 1] * k), Math.fround(F[o + 2] * k));
      }
      case 3: return new Vec4(F[o], F[o + 1], F[o + 2], F[o + 3]);
      case 5: return S[s] && typeof S[s] === 'object' ? S[s].value : S[s];
      case 6: return F[o] !== 0;
      case 8: return F[o];
      }
      return undefined;
    }
    function write(s, type, angle, v, soundVolume) {
      if (!Number.isInteger(s) || s < 0) return;
      const o = s * 4;
      if (type === 5) {
        if (v === null || v === undefined) return;
        const entry = S[s], values = entry && typeof entry === 'object' ? entry.values : null;
        let t = String(v);
        if (values) { t = t.split('\u0000', 1)[0]; if (!values.includes(t)) t = values[0]; }
        if (read(s, type, angle) !== t) { if (values) entry.value = t; else S[s] = t; mark(s); } return;
      }
      if (type === 6 || type === 8) {
        if (typeof v !== 'boolean') return;
        const n = v ? 1 : 0; if (F[o] !== n) { F[o] = n; mark(s); } return;
      }
      if (type === 0) {
        if (typeof v !== 'number') return;
        const n = v | 0; if (I[s] !== n) { I[s] = n; mark(s); } return;
      }
      if (type === 4) {
        if (typeof v !== 'number') return;
        const n = Math.fround(Math.fround(v) * (angle ? TO_RADIANS : 1));
        if (!Number.isFinite(n)) return;
        const changed = !Object.is(F[o], n);
        F[o] = n;
        if (changed) mark(s);
        if (soundVolume) host.soundVolumeWritten(s);
        return;
      }
      if (type >= 1 && type <= 3) {
        const scalar = typeof v === 'number', count = type + 1;
        if (!scalar && (v === null || typeof v !== 'object')) return;
        const values = scalar ? Array(count).fill(v) : [v.x, v.y];
        if (!scalar && count > 2) values.push(v.z);
        if (!scalar && count > 3) values.push(v.w);
        if (values.some(n => typeof n !== 'number')) return;
        const k = type === 2 && angle && !scalar ? TO_RADIANS : 1;
        for (let lane = 0; lane < count; lane++) values[lane] = Math.fround(Math.fround(values[lane]) * k);
        if (!values.every(n => Number.isFinite(n))) return;
        let changed = false;
        for (let lane = 0; lane < count; lane++) if (!Object.is(F[o + lane], values[lane])) changed = true;
        if (changed) { for (let lane = 0; lane < count; lane++) F[o + lane] = values[lane]; mark(s); }
      }
    }
    function accessor(slotOf, f, receiverAllowed) {
      const descriptor = {
        get() {
          if (receiverAllowed && !receiverAllowed(this)) return undefined;
          return read(slotOf(this) + f.rel, f.type, f.angle);
        },
        enumerable: true, configurable: true
      };
      if (!f.readonly) descriptor.set = function (v) {
        if (!receiverAllowed || receiverAllowed(this)) write(slotOf(this) + f.rel, f.type, f.angle, v, f.soundVolume);
      };
      nativeFields.set(descriptor.get, f);
      return descriptor;
    }
    function hidden(object, values) {
      for (const key in values) Object.defineProperty(object, key, { value: values[key], writable: true });
      return object;
    }

    """# + WPEParityScriptLayers.layers + "\n" + #"""
    // Bindings and events.
    const NAMES = host.eventNames;
    const bindings = [];
    let current = null;
    let compilingBinding = -1;
    function assetBinding() { return current ? current.index : compilingBinding; }
    let currentEvent = -1;
    function report(b, e) { host.error(b ? b.name : '', String(e && e.stack ? e + '\n' + e.stack : e)); }
    const modules = new Map();
    function importer(path) {
      return function (specifier) {
        const resolved = host.resolve(specifier, path);
        let namespace = modules.get(resolved);
        if (namespace !== undefined) return namespace;
        const fn = host.load(resolved);
        if (typeof fn !== 'function') throw new SyntaxError("Cannot find module '" + specifier + "'");
        namespace = Object.create(null);
        modules.set(resolved, namespace);
        fn(importer(resolved), (name, get) => Object.defineProperty(namespace, name, { get, enumerable: true }), undefined, undefined);
        return namespace;
      };
    }
    host.addBinding = function (fn, name, path, index, layerIndex, slot, type, angle, readonly, vars, soundVolume, nullGlobalAliases) {
      const owner = owners[slot];
      const targetLayer = layerIndex < 0 ? null : table[layerIndex];
      const layer = layerIndex < 0 ? owner : targetLayer;
      const exports = Object.create(null);
      const previous = current, previousCompile = compilingBinding, previousEvent = currentEvent;
      current = null;
      compilingBinding = index;
      currentEvent = -1;
      let aliases = null;
      try {
        // Native sound property globals have null aliases; the module still executes exactly once.
        const setAliases = fn(importer(path), (n, get) => Object.defineProperty(exports, n, { get, enumerable: true }),
          nullGlobalAliases ? null : layer, nullGlobalAliases ? null : owner);
        if (nullGlobalAliases) aliases = setAliases;
      } catch (e) { report({ name }, e); return -1; }
      finally { current = previous; compilingBinding = previousCompile; currentEvent = previousEvent; }
      // 181647aa0.c:622-626 keeps __workshopId only when the export is a string.
      const workshopId = typeof exports.__workshopId === 'string' ? exports.__workshopId : '';
      const b = { name, path, index, layer, targetLayer, owner, slot, type, angle, readonly, soundVolume, aliases, exports, workshopId, fns: [], bits: 0, disabled: 0, dead: false, initialized: false, timers: new Map() };
      for (let id = 0; id < NAMES.length; id++) {
        const f = NAMES[id] && exports[NAMES[id]];
        if (typeof f === 'function') { b.fns[id] = f; b.bits |= 1 << id; }
      }
      if (vars && exports.scriptProperties) _Internal.updateScriptProperties(exports, vars);
      bindings.push(b);
      return b.bits;
    };
    function call(b, id, args) {
      const previous = current;
      const previousEvent = currentEvent;
      current = b;
      currentEvent = id;
      const previousAliases = b.aliases ? b.aliases(b.layer, b.owner, true) : null;
      try { return b.fns[id].apply(undefined, args); }
      catch (e) { b.disabled |= 1 << id; report(b, e); return undefined; }
      finally {
        if (b.aliases) b.aliases(previousAliases[0], previousAliases[1], false);
        current = previous;
        currentEvent = previousEvent;
      }
    }
    function valueEvent(b, id) {
      const r = call(b, id, [read(b.slot, b.type, b.angle)]);
      if (!b.readonly && r !== undefined && b.slot >= 0) write(b.slot, b.type, b.angle, r, b.soundVolume);
    }
    host.init = function (first) {
      for (let i = first; i < bindings.length; i++) {
        const b = bindings[i];
        if (b.initialized || b.dead) continue;
        b.initialized = true;
        if (b.fns[0] && !(b.disabled & 1)) valueEvent(b, 0);
      }
    };
    host.tick = function () {
      runTimers(G[0]);
      stepAnimations(G[0]);
      for (let i = 0; i < bindings.length; i++) { const b = bindings[i]; if (b.fns[1] && !b.dead && !(b.disabled & 2)) valueEvent(b, 1); }
      for (const a of engineAnimations) a.fresh = false;
      if (pending.size) flushDestroys();
    };
    function payload(id, json) {
      if (id === 4) return [_Internal.convertUserProperties(json)];
      if (id === 2) { const p = JSON.parse(json); return [new Vec2(p[0], p[1])]; }
      const p = json ? JSON.parse(json) : undefined;
      if (id >= 8 && id <= 13 && p) {
        return [{ worldPosition: new Vec3(p.world[0], p.world[1], p.world[2]),
          localPosition: new Vec3(p.local[0], p.local[1], p.local[2]), hitBox: p.hitBox }];
      }
      if (id === 6) return [p];
      if (id === 17 && p) {
        for (const k in p) if (Array.isArray(p[k]) && p[k].length === 3) p[k] = new Vec3(p[k][0], p[k][1], p[k][2]);
      }
      return [p];
    }
    // `target` -1 reaches every binding; a layer index reaches that layer's bindings and those without a layer.
    host.dispatch = function (id, target, json, exclusive) {
      const args = payload(id, json);
      for (let i = 0; i < bindings.length; i++) {
        const b = bindings[i];
        if (!b.fns[id] || b.dead || (b.disabled & (1 << id))) continue;
        if (target >= 0 && (b.targetLayer !== null || id === 20 || exclusive) && b.targetLayer !== table[target]) continue;
        const result = call(b, id, id === 6 ? [args[0], read(b.slot, b.type, b.angle)] : args);
        if (id === 6 && !b.readonly && result !== undefined) write(b.slot, b.type, b.angle, result, b.soundVolume);
      }
    };
    function flushDestroys() {
      // 14018b390 copies and clears the pending collection before invoking object destruction.
      // Requests made by destroy callbacks belong to the following sweep.
      const snapshot = Array.from(pending);
      pending.clear();
      for (const layer of snapshot) {
        if (!host.destroyed(layer.__index)) continue;
        // 1401909c0 removes a successfully deleted object from the live pending set as well:
        // an earlier callback may have queued this later member of the same snapshot again.
        pending.delete(layer);
        // Original common membership is already gone when the layer's destroy callback executes.
        order.splice(order.indexOf(layer), 1);
        for (const b of bindings) if (b.targetLayer === layer && !b.dead) { if (b.fns[3] && !(b.disabled & 8)) call(b, 3, []); b.dead = true; b.timers.clear(); }
        // 181620620 and the bounded original receiver probe: a retained JS wrapper does not keep
        // the deleted native object alive. Its typed getters/methods yield undefined, setters no-op.
        delete table[layer.__index];
      }
    }
    host.destroyAll = function () {
      for (const b of bindings) if (b.fns[3] && !b.dead && !(b.disabled & 8)) call(b, 3, []);
      for (const b of bindings) { b.dead = true; b.timers.clear(); }
    };

    // Each script takes its own timer snapshot at its sweep. Stable IDs also keep cancellation safe.
    let timerId = 0;
    function requireScope(name) {
      if (!current) throw new SyntaxError(name + ' cannot be called from global scope.');
    }
    function addTimer(callback, delay, every) {
      requireScope(every ? 'setInterval' : 'setTimeout');
      if (typeof callback !== 'function' || (every && typeof delay !== 'number')) return undefined;
      const seconds = typeof delay === 'number' ? Math.fround(delay / 1000) : 0;
      if (every && seconds <= 0) return undefined;
      const id = ++timerId, owner = current;
      owner.timers.set(id, { callback, remaining: seconds, period: seconds, repeat: every });
      return () => { requireScope('clearTimeout'); return owner.timers.delete(id); };
    }
    function runTimers(dt) {
      for (const b of bindings) {
        if (b.dead || b.timers.size === 0) continue;
        const snapshot = Array.from(b.timers.keys());
        for (const id of snapshot) {
          const t = b.timers.get(id);
          if (!t) continue;
          t.remaining = Math.fround(t.remaining - dt);
          if (t.remaining > 0) continue;
          const previous = current;
          current = b;
          const previousAliases = b.aliases ? b.aliases(b.layer, b.owner, true) : null;
          try { t.callback(); } catch (e) { report(b, e); } finally {
            if (b.aliases) b.aliases(previousAliases[0], previousAliases[1], false);
            current = previous;
          }
          if (!b.timers.has(id)) continue;
          if (t.repeat) t.remaining = t.period; else b.timers.delete(id);
        }
      }
    }
    const setTimeout = (callback, delay) => addTimer(callback, delay, false);
    const setInterval = (callback, delay) => addTimer(callback, delay, true);
    const clearTimeout = () => { requireScope('clearTimeout'); return false; };

    const VECTOR_KEYS = ['x', 'y', 'z', 'w'], EASINGS = ['linear', 'easeIn', 'easeOut', 'easeInOut'];
    const FIELD_COMPONENTS = { 0: 1, 4: 1, 1: 2, 2: 3, 3: 4 };
    let engineAnimations = [], animationCallbacksPending = false;
    function animationValue(v) {
      if (typeof v === 'number') {
        if (!Number.isFinite(v)) throw new TypeError('Animation values must be finite.');
        return [v];
      }
      const proto = v !== null && (typeof v === 'object' || typeof v === 'function') ? Object.getPrototypeOf(v) : null;
      const count = proto === Vec2.prototype ? 2 : proto === Vec3.prototype ? 3 : proto === Vec4.prototype ? 4 : 0;
      if (count === 0) throw new TypeError('Animation values must be numbers or Vec2, Vec3 or Vec4 objects.');
      const values = [];
      for (let i = 0; i < count; i++) {
        const c = v[VECTOR_KEYS[i]];
        if (typeof c !== 'number' || !Number.isFinite(c)) throw new TypeError('Animation vector components must be finite numbers.');
        values.push(c);
      }
      return values;
    }
    function animationSeconds(options, keys, message) {
      for (let i = 0; i < keys.length; i++) {
        const v = options[keys[i]];
        if (v === undefined) continue;
        if (typeof v !== 'number' || !Number.isFinite(v) || v < 0) throw new TypeError(message);
        return i === 1 ? v : v / 1000;
      }
      return -1;
    }
    function animationCallback(options, key) {
      const f = options[key];
      if (f !== undefined && typeof f !== 'function') throw new TypeError('Animation callbacks must be functions.');
      return f === undefined ? null : f;
    }
    function animationDescriptor(target, prop) {
      for (let o = target; o !== null; o = Object.getPrototypeOf(o)) {
        const d = Object.getOwnPropertyDescriptor(o, prop);
        if (d) return d;
      }
      return undefined;
    }
    function finishAnimation(a, completed, notify) {
      if (!a.alive && notify) return;
      a.alive = false;
      a.fromKnown = false;
      a.completed = completed && notify;
      a.pending = notify && (a.completed ? a.onComplete !== null || a.thens.length > 0 : a.onCancelled !== null);
      a.state = notify ? (completed ? 1 : 2) : 3;
      if (!completed || !a.pending) a.released = true;
      if (!a.completed) { a.onComplete = null; a.thens = []; } else a.onCancelled = null;
      if (a.pending) animationCallbacksPending = true;
      else a.onCancelled = null;
    }
    function writeAnimation(a, t) {
      const values = a.to.map((to, i) => t > 0 ? (t < 1 ? to * t + (1 - t) * a.from[i] : to) : a.from[i]);
      let v = values[0];
      if (values.length > 1) {
        v = Object.create(values.length === 2 ? Vec2.prototype : values.length === 3 ? Vec3.prototype : Vec4.prototype);
        values.forEach((n, i) => { v[VECTOR_KEYS[i]] = n; });
      }
      if (a.setter) a.setter.call(undefined, v);
      else if (a.field) a.target[a.prop] = v;
      else if (!Reflect.set(a.target, a.prop, v)) throw new TypeError('The animation property is not writable.');
    }
    function stepAnimation(a, t, readFrom) {
      if (a.layer && !liveLayer(a.layer)) { finishAnimation(a, false, true); return false; }
      const b = a.owner, previous = current;
      current = b;
      const previousAliases = b.aliases ? b.aliases(b.layer, b.owner, true) : null;
      try {
        if (readFrom && !a.fromKnown) {
          const from = animationValue(a.getter ? a.getter.call(undefined) : a.target[a.prop]);
          if (from.length !== a.to.length) throw new TypeError('Animation endpoints must have the same numeric or vector type.');
          a.from = from;
        }
        writeAnimation(a, t);
        return true;
      } catch (e) { finishAnimation(a, false, true); report(b, e); return false; }
      finally {
        if (previousAliases) b.aliases(previousAliases[0], previousAliases[1], false);
        current = previous;
      }
    }
    function runAnimationCallbacks() {
      if (!animationCallbacksPending) return;
      animationCallbacksPending = false;
      const count = engineAnimations.length;
      for (let i = 0; i < count; i++) {
        const a = engineAnimations[i];
        if (!a.pending) continue;
        a.pending = false;
        if (a.owner.dead) { finishAnimation(a, false, false); continue; }
        if (a.completed) {
          const callbacks = (a.onComplete ? [a.onComplete] : []).concat(a.thens);
          a.onComplete = null;
          a.thens = [];
          for (const callback of callbacks) runEndedCallback({ owner: a.owner, callback });
        } else {
          const callback = a.onCancelled;
          a.onCancelled = null;
          runEndedCallback({ owner: a.owner, callback });
        }
        if (a.pending) animationCallbacksPending = true;
        else a.released = true;
      }
    }
    function stepAnimations(dt) {
      const count = engineAnimations.length, stepping = dt > 0 && dt < Infinity;
      if (count === 0) return;
      for (let i = 0; i < count; i++) {
        const a = engineAnimations[i];
        if (!a.alive || (a.fresh && (a.fromKnown || a.duration > 0 || a.delay > 0))) continue;
        if (a.owner.dead) { finishAnimation(a, false, false); continue; }
        if (a.delay > 0) {
          if (!stepping) continue;
          a.delay = Math.max(a.delay - dt, 0);
          if (a.delay > 0) continue;
          const t = !a.fromKnown && a.duration === 0 ? 1 : 0;
          if (stepAnimation(a, t, true) && a.alive && t === 1) finishAnimation(a, true, true);
          continue;
        }
        a.fromKnown = false;
        if (a.duration > 0 && !stepping) continue;
        a.elapsed = Math.min(a.elapsed + (dt >= 0 ? dt : 0), a.duration);
        const t = a.duration > 0 ? a.elapsed / a.duration : 1, u = 1 - t;
        const eased = a.easing === 1 ? t * t : a.easing === 2 ? (2 - t) * t
          : a.easing === 3 ? (t < 0.5 ? (t + t) * t : 1 - (u + u) * u) : t;
        if (stepAnimation(a, eased, false) && a.alive && t >= 1) finishAnimation(a, true, true);
      }
      runAnimationCallbacks();
      engineAnimations = engineAnimations.filter(a => a.alive || a.pending);
    }
    function animate(...args) {
      if (!current) throw new TypeError('engine.animate must be called from a running script event or callback.');
      const argc = args.length, options = args[argc - 1];
      if ((argc !== 4 && argc !== 5) || options === null || (typeof options !== 'object' && typeof options !== 'function')) {
        throw new TypeError('engine.animate requires a target and property, or getter and setter, followed by [from,] to and options.');
      }
      const a = { owner: current, target: undefined, prop: undefined, getter: null, setter: null, field: null, layer: null,
        from: null, to: null, duration: 0, delay: 0, elapsed: 0, easing: 0, onComplete: null, onCancelled: null, thens: [],
        alive: true, completed: false, pending: false, released: false, state: 0, fromKnown: argc === 5, fresh: true };
      const [first, second] = args;
      if (typeof first === 'function' && typeof second === 'function') {
        a.getter = first;
        a.setter = second;
      } else {
        if (first === null || (typeof first !== 'object' && typeof first !== 'function') || typeof second !== 'string') {
          throw new TypeError('engine.animate requires an object and property name, or getter and setter functions.');
        }
        a.target = first;
        a.prop = second;
        const d = animationDescriptor(first, second);
        a.field = d && d.get ? nativeFields.get(d.get) || null : null;
        if (LayerProto.isPrototypeOf(first)) {
          if (!liveLayer(first)) throw new TypeError('The animation target no longer exists.');
          a.layer = first;
        }
        if ((a.layer || a.field) && (!a.field || a.field.readonly || !(a.field.type in FIELD_COMPONENTS))) {
          throw new TypeError('The animation target must be a writable property.');
        }
        if (d && ('value' in d ? !d.writable : d.set === undefined)) throw new TypeError('The animation property is not writable.');
      }
      a.duration = animationSeconds(options, ['milliseconds', 'seconds', 'duration'],
        'Animation duration must be a finite, nonnegative number.');
      if (a.duration < 0) throw new TypeError('Animation options require milliseconds, seconds or duration.');
      a.delay = Math.max(animationSeconds(options, ['delaymilliseconds', 'delayseconds', 'delay'],
        'Animation delay must be a finite, nonnegative number.'), 0);
      a.onComplete = animationCallback(options, 'onComplete');
      a.onCancelled = animationCallback(options, 'onCancelled');
      const easing = options.easing;
      if (easing !== undefined) {
        a.easing = typeof easing === 'string' ? EASINGS.indexOf(easing) : -1;
        if (a.easing < 0) throw new TypeError('Animation easing must be linear, easeIn, easeOut or easeInOut.');
      }
      a.to = animationValue(args[argc - 2]);
      if (argc === 5 || a.delay === 0) {
        a.from = animationValue(argc === 5 ? args[2] : a.getter ? a.getter.call(undefined) : first[second]);
        if (a.from.length !== a.to.length) throw new TypeError('Animation endpoints must have the same numeric or vector type.');
      }
      if (a.field && FIELD_COMPONENTS[a.field.type] !== a.to.length) {
        throw new TypeError("Animation endpoints must match the target property's numeric or vector type.");
      }
      const handle = function () {
        if (!current) throw new TypeError('Animations can only be cancelled from a running script event or callback.');
        if (a.released) return false;
        const running = a.alive;
        finishAnimation(a, false, true);
        return running;
      };
      handle.then = function (callback) {
        if (!current) throw new TypeError('Animation completion callbacks must be registered from a running script event or callback.');
        if (arguments.length !== 1 || typeof callback !== 'function') throw new TypeError('Animation then requires one callback function.');
        if (a.state === 2 || a.state === 3) return handle;
        if (a.released) {
          if (a.state === 1) callback();
          return handle;
        }
        a.thens.push(callback);
        if (a.completed) { a.pending = true; animationCallbacksPending = true; }
        return handle;
      };
      for (const other of engineAnimations) {
        if (other.alive && ((a.target !== undefined && other.target === a.target && other.prop === a.prop)
            || (a.getter !== null && other.getter === a.getter && other.setter === a.setter))) finishAnimation(other, false, true);
      }
      engineAnimations.push(a);
      if (a.fromKnown && a.delay === 0) {
        try { writeAnimation(a, 0); } catch (e) { finishAnimation(a, false, true); throw e; }
      }
      return handle;
    }

    // Host objects.
    const audio = host.audio;
    const engine = {
      AUDIO_RESOLUTION_16: 16, AUDIO_RESOLUTION_32: 32, AUDIO_RESOLUTION_64: 64,
      get frametime() { return G[0]; },
      get runtime() { return G[1]; },
      get timeOfDay() { return G[2]; },
      get canvasSize() { return new Vec2(G[3], G[4]); },
      get screenResolution() { return new Vec2(G[5], G[6]); },
      userProperties: {},
      registerAsset(path, precache) {
        if (current) throw new SyntaxError('registerAsset can only be called from global scope.');
        if (typeof path !== 'string' || compilingBinding < 0) return null;
        const nul = assetIndexOf(path, '\u0000');
        const canonical = assetWellFormed(nul < 0 ? path : assetSlice(path, 0, nul));
        return host.registerAsset(compilingBinding, canonical, typeof precache === 'boolean' ? precache : false)
          ? canonical : null;
      },
      registerAudioBuffers(resolution) {
        if (!argument(resolution, 8)) return null;
        const start = resolution === 16 ? 0 : resolution === 32 ? 48 : resolution === 64 ? 144 : -1;
        if (start < 0) return null;
        host.registerAudio(resolution);
        return { left: audio.subarray(start, start + resolution),
          right: audio.subarray(start + resolution, start + 2 * resolution),
          average: audio.subarray(start + 2 * resolution, start + 3 * resolution), resolution };
      },
      isDesktopDevice() { return true; }, isMobileDevice() { return false; },
      isWallpaper() { return true; }, isScreensaver() { return false; }, isRunningInEditor() { return false; },
      isPortrait() { return G[6] > G[5]; }, isLandscape() { return G[5] >= G[6]; },
      openUserShortcut(name) {
        if (!argument(name, 0x200)) return false;
        const status = host.openUserShortcut(name, currentEvent);
        if (status === 2) throw new SyntaxError('Cannot execute user command outside of cursor callbacks.');
        if (status === 3) throw new SyntaxError('Cannot execute more than one user command per cursor click.');
        return status === 1;
      },
      setTimeout, setInterval, clearTimeout, animate
    };
    const input = {
      get cursorScreenPosition() { return new Vec2(G[7], G[8]); },
      get cursorWorldPosition() { return new Vec3(G[9], G[10], G[11]); },
      get cursorLeftDown() { return G[12] !== 0; }
    };
    """# + WPEParityScriptLayers.scene + "\n" + WPEParityScriptModels.source + "\n" + #"""
    const general = Object.create(null);
    for (const f of host.sceneFields) {
      Object.defineProperty(scene, f.name, accessor(() => host.sceneBase, f));
      Object.defineProperty(general, f.name, accessor(() => host.sceneBase, f));
      owners[host.sceneBase + f.rel] = general;
    }
    host.addPathItem = function (base, fields, layer, index, id, clockSource) {
      const camera = table[layer];
      const op = (code, value = 0) => liveLayer(camera) ? host.pathCommand(layer, index, code, value) : undefined;
      const item = hidden({}, {
        play() { op(0); }, pause() { op(1); }, stop() { op(2); }, reset() { op(3); }, restart() { op(4); },
        isPlaying() { const r = op(5); return r == null ? undefined : r === 1; },
        getFrame() { const r = op(6); return r == null ? undefined : r; },
        setFrame(frame) { if (typeof frame === 'number' && Number.isFinite(Math.fround(frame))) op(7, frame); }
      });
      for (const f of fields) {
        Object.defineProperty(item, f.name, accessor(() => base, f, o => o === item && liveLayer(camera)));
        owners[base + f.rel] = item;
      }
      Object.defineProperty(item, 'id', { get: () => liveLayer(camera) ? id : undefined, enumerable: true });
      Object.defineProperty(item, 'clockSource', { get: () => liveLayer(camera) ? clockSource : undefined, enumerable: true });
      Object.defineProperty(item, 'fps', { get() { const r = op(8); return r == null ? undefined : r; }, enumerable: true });
      Object.defineProperty(item, 'frameCount', { get() { const r = op(9); return r == null ? undefined : r; }, enumerable: true });
      Object.defineProperty(item, 'duration', { get() { const r = op(10); return r == null ? undefined : r; }, enumerable: true });
    };
    function storageScope(location) { return location === 'global' ? 0 : 1; }
    function storageKey(key) { if (typeof key !== 'string') throw new TypeError('localStorage key must be a string'); return key; }
    function storagePhase() { if (!current) throw new SyntaxError('localStorage cannot be called from global scope.'); }
    const localStorage = {
      LOCATION_GLOBAL: 'global', LOCATION_SCREEN: 'screen',
      get(key, location) {
        storagePhase(); storageKey(key);
        const text = host.storageGet(key, storageScope(location));
        return text == null ? undefined : JSON.parse(text);
      },
      set(key, value, location) {
        storagePhase(); storageKey(key);
        const text = JSON.stringify(value);
        if (text === undefined) throw new TypeError('Unsupported localStorage value');
        if (!host.storageSet(key, text, storageScope(location))) throw new Error('LocalStorageSet failed, possibly out of memory.');
      },
      delete(key, location) {
        storagePhase(); storageKey(key);
        return host.storageDelete(key, storageScope(location));
      },
      clear(location) {
        storagePhase();
        return host.storageClear(storageScope(location));
      }
    };
    const log = level => (...args) => host.log(level, args.map(a => typeof a === 'string' ? a : String(a)).join(' '));
    const console = { log: log(0), info: log(0), debug: log(0), warn: log(1), error: log(2) };
    host.setUserProperties = function (json) { engine.userProperties = _Internal.convertUserProperties(json); };
    host.applyScriptProperties = function (index, vars) {
      const b = bindings[index];
      if (b && b.exports.scriptProperties) _Internal.updateScriptProperties(b.exports, vars);
    };
    for (const [key, value] of Object.entries({ engine, input, thisScene: scene, localStorage, console })) {
      Object.defineProperty(global, key, { value, writable: true, configurable: true });
    }
    })
    """#
}
