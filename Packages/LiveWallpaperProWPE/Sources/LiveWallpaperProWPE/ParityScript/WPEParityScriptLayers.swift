/// Layer wrappers and the dedicated scene callback protocol, inserted into the Prelude's host closure.
/// These fragments share its slots, bindings, current phase, common order and deferred pending set.
enum WPEParityScriptLayers {
    static let layers = #"""
    // Layers, in scene order; `table` keeps every layer the engine knows by its index.
    const table = [], order = [], pending = new Set(), owners = [];
    // __index is immutable. The private cache owns receiver admission; script properties cannot revive it.
    function liveLayer(receiver) { return receiver != null && table[receiver.__index] === receiver; }
    // Identity only: playback remains in the product's existing video source.
    const videoOwners = new WeakMap();
    // Keyed by the layer wrapper so a deleted layer's callbacks are unreachable from the engine.
    let videoEndedCallbacks = new WeakMap();
    // Method overloads are a separate protocol from property writes: vectors require their native class,
    // int32 is selected before float, and serialized configuration is passed as text.
    function argument(value, mask) {
      if ((mask & 0x200) && typeof value === 'string') return { type: 0x200, value };
      if ((mask & 2) && typeof value === 'boolean') return { type: 2, value };
      if ((mask & 8) && typeof value === 'number' && Number.isInteger(value) && value >= -2147483648 && value <= 2147483647)
        return { type: 8, value: value | 0 };
      if ((mask & 4) && typeof value === 'number') return { type: 4, value: Math.fround(value) };
      if ((mask & 0x10) && value instanceof Vec2) return { type: 0x10, value };
      if ((mask & 0x20) && value instanceof Vec3) return { type: 0x20, value };
      if ((mask & 0x40) && value instanceof Vec4) return { type: 0x40, value };
      if ((mask & 0x800) && value && order.includes(value)) return { type: 0x800, value };
      if ((mask & 0x400) && value !== null && typeof value === 'object') return { type: 0x400, value: _Internal.stringifyConfig(value) };
      return null;
    }
    // IAnimation: one wrapper per host handle. Op numbers are WPEParityScriptEngine.AnimationCommand raw values.
    const animations = [], animationHandles = new WeakMap();
    function getAnimation(slot, layer, name) {
      const handle = host.findAnimation(slot, layer, typeof name === 'string' ? name : '');
      if (handle < 0) return undefined;
      if (!animations[handle]) {
        animations[handle] = Object.create(AnimationProto);
        animationHandles.set(animations[handle], handle);
      }
      return animations[handle];
    }
    function animationCommand(wrapper, op, value = 0) {
      const handle = animationHandles.get(wrapper);
      return handle === undefined ? undefined : host.animationCommand(handle, op, value);
    }
    const AnimationProto = {
      play() { animationCommand(this, 0); },
      pause() { animationCommand(this, 1); },
      stop() { animationCommand(this, 2); },
      isPlaying() { const r = animationCommand(this, 3); return r === undefined ? undefined : r === 1; },
      setFrame(frame) { const a = argument(frame, 4); if (a) animationCommand(this, 4, a.value); },
      getFrame() { return animationCommand(this, 5); },
      get rate() { return animationCommand(this, 6); },
      set rate(value) {
        const n = typeof value === 'number' ? Math.fround(value) : NaN;
        if (Number.isFinite(n)) animationCommand(this, 7, n);
      },
      get fps() { return animationCommand(this, 8); },
      get frameCount() { return animationCommand(this, 9); },
      get duration() { return animationCommand(this, 10); },
      get name() {
        const handle = animationHandles.get(this);
        return handle === undefined ? undefined : host.animationName(handle);
      }
    };
    // ITextureAnimation: one wrapper per image layer index. Op numbers are
    // WPEParityScriptEngine.TextureAnimationCommand raw values; null from the host means no sprite sheet.
    const textureAnimations = [], textureAnimationOwners = new WeakMap();
    function getTextureAnimation(layer) {
      if (textureAnimations[layer.__index]) return textureAnimations[layer.__index];
      if (host.textureAnimationCommand(layer.__index, 9, 0) == null) return null;
      const wrapper = Object.create(TextureAnimationProto);
      textureAnimationOwners.set(wrapper, layer.__index);
      return textureAnimations[layer.__index] = wrapper;
    }
    function textureAnimationCommand(wrapper, op, value = 0) {
      const index = textureAnimationOwners.get(wrapper);
      const r = index === undefined ? null : host.textureAnimationCommand(index, op, value);
      return r == null ? undefined : r;
    }
    const TextureAnimationProto = {
      play() { textureAnimationCommand(this, 0); },
      pause() { textureAnimationCommand(this, 1); },
      stop() { textureAnimationCommand(this, 2); },
      isPlaying() { const r = textureAnimationCommand(this, 3); return r === undefined ? undefined : r === 1; },
      getFrame() { return textureAnimationCommand(this, 4); },
      setFrame(frame) { const a = argument(frame, 8); if (a) textureAnimationCommand(this, 5, a.value); },
      join() { textureAnimationCommand(this, 6); },
      get rate() { return textureAnimationCommand(this, 7); },
      set rate(value) {
        const n = typeof value === 'number' ? Math.fround(value) : NaN;
        if (Number.isFinite(n)) textureAnimationCommand(this, 8, n);
      },
      get frameCount() { return textureAnimationCommand(this, 9); },
      get duration() { return textureAnimationCommand(this, 10); }
    };
    // IAnimationLayer: one wrapper per puppet animation layer. Op numbers are
    // WPEParityScriptEngine.AnimationLayerCommand raw values; null from the host means no such puppet layer.
    const animationLayerOwners = new WeakMap();
    function animationLayerLive(wrapper) {
      const owner = animationLayerOwners.get(wrapper);
      return owner !== undefined && liveLayer(table[owner.layer]);
    }
    function animationLayerCommand(wrapper, op, value = 0) {
      if (!animationLayerLive(wrapper)) return undefined;
      const owner = animationLayerOwners.get(wrapper);
      const r = host.animationLayerCommand(owner.layer, owner.index, op, value);
      return r == null ? undefined : r;
    }
    function animationLayerState(wrapper, op, name = '', value) {
      if (!animationLayerLive(wrapper)) return undefined;
      const owner = animationLayerOwners.get(wrapper);
      return host.animationLayerState(owner.layer, owner.index, op, name, value);
    }
    // Entries whose animation the puppet lacks get no native layer (1401fcc20), and destroyed or finished
    // played-once layers have none left; the host answers nil for them.
    function puppetAnimationLayers(layer) {
      layer.__dynamicLayers = layer.__dynamicLayers.filter(w => animationEndedCallbacks.has(w) || animationLayerCommand(w, 7) !== undefined);
      const list = layer.__animationLayers.concat(layer.__dynamicLayers).filter(w => animationLayerCommand(w, 7) !== undefined);
      const order = host.animationLayerOrder(layer.__index);
      if (!order) return list;
      const position = w => order.indexOf(animationLayerOwners.get(w).index);
      return list.sort((a, b) => position(a) - position(b));
    }
    function findAnimationLayer(layer, key) {
      const a = argument(key, 8 | 0x200);
      if (!a) return undefined;
      const list = puppetAnimationLayers(layer);
      if (a.type === 8) return list[a.value];
      let found;
      if (a.value !== '') for (const w of list) if (w.name === a.value) found = w;
      return found;
    }
    // An animation name or a config object, with `config` members overriding; null when nothing was created.
    function createAnimationLayer(layer, animation, config, once) {
      let spec;
      if (typeof animation === 'string') spec = { animation };
      else if (animation !== null && typeof animation === 'object') spec = Object.assign({}, animation);
      else return null;
      if (config !== null && typeof config === 'object') Object.assign(spec, config);
      const index = host.createAnimationLayer(layer.__index, _Internal.stringifyConfig(spec), once);
      if (index < 0) return null;
      const wrapper = Object.create(DynamicAnimationLayerProto);
      animationLayerOwners.set(wrapper, { layer: layer.__index, index });
      layer.__dynamicLayers.push(wrapper);
      return wrapper;
    }
    let animationEndedCallbacks = new WeakMap();
    function destroyAnimationLayer(layer, key) {
      const wrapper = animationLayerOwners.has(key) ? key : findAnimationLayer(layer, key);
      const owner = wrapper && animationLayerOwners.get(wrapper);
      if (!owner || owner.layer !== layer.__index || !host.destroyAnimationLayer(owner.layer, owner.index)) return false;
      animationEndedCallbacks.delete(wrapper);
      return true;
    }
    const AnimationLayerMethods = {
      play() { animationLayerCommand(this, 0); },
      pause() { animationLayerCommand(this, 1); },
      stop() { animationLayerCommand(this, 2); },
      isPlaying() { const r = animationLayerCommand(this, 3); return r === undefined ? undefined : r === 1; },
      setFrame(frame) { const a = argument(frame, 4); if (a) animationLayerCommand(this, 4, a.value); },
      getFrame() { return animationLayerCommand(this, 5); },
      get fps() { return animationLayerCommand(this, 6); },
      get frameCount() { return animationLayerCommand(this, 7); },
      get duration() { return animationLayerCommand(this, 8); },
      requestTarget(name, options) {
        if (typeof name !== 'string') return undefined;
        if (options === undefined) return animationLayerState(this, 9, name);
        const a = argument(options, 0x400);
        return a ? animationLayerState(this, 9, name, a.value) : undefined;
      },
      getTarget() { return animationLayerState(this, 10); },
      getState() { return animationLayerState(this, 11); },
      getAvailableTargetRequests(target) {
        if (target === undefined) return animationLayerState(this, 12);
        return typeof target === 'string' ? animationLayerState(this, 12, target, true) : undefined;
      },
      setBlendParameter(name, value) {
        const a = argument(value, 4);
        return typeof name === 'string' && a ? animationLayerState(this, 13, name, a.value) : undefined;
      },
      getBlendParameter(name) {
        if (typeof name !== 'string') return undefined;
        const r = animationLayerState(this, 14, name);
        if (r === null) throw new Error('Blend parameter does not exist on this animation layer.');
        return r;
      },
      resetBlendParameter(name) { return typeof name === 'string' ? animationLayerState(this, 15, name) : undefined; },
      resetBlendParameters() { return animationLayerState(this, 16); },
      addEndedCallback(callback) {
        if (typeof callback !== 'function' || !animationLayerLive(this)) return;
        let list = animationEndedCallbacks.get(this);
        if (!list) animationEndedCallbacks.set(this, list = []);
        list.push({ owner: current, callback });
      }
    };
    const AnimationLayerProto = Object.create(AnimationLayerMethods);
    for (const f of host.animationLayerFields) {
      Object.defineProperty(AnimationLayerProto, f.name, accessor(o => o.__base, f, animationLayerLive));
    }
    // Script-created layers own no descriptor slots; their fields read and write the puppet layer directly.
    const DynamicAnimationLayerProto = Object.create(AnimationLayerMethods);
    const dynamicFieldMasks = { visible: 2, additive: 2, blendin: 2, blendout: 2, name: 0x200, rate: 4, blend: 4, blendtime: 4 };
    for (const name of Object.keys(dynamicFieldMasks)) {
      Object.defineProperty(DynamicAnimationLayerProto, name, {
        get() {
          if (!animationLayerLive(this)) return undefined;
          const owner = animationLayerOwners.get(this);
          const r = host.animationLayerField(owner.layer, owner.index, name, undefined);
          return r == null ? undefined : r;
        },
        set(value) {
          const a = argument(value, dynamicFieldMasks[name]);
          if (!a || !animationLayerLive(this)) return;
          const owner = animationLayerOwners.get(this);
          host.animationLayerField(owner.layer, owner.index, name, a.value);
        },
        enumerable: true, configurable: true
      });
    }
    // Runs one ended callback in its registering binding's scope.
    function runEndedCallback(entry) {
      const b = entry.owner;
      if (b && b.dead) return;
      const previous = current;
      current = b;
      const previousAliases = b && b.aliases ? b.aliases(b.layer, b.owner, true) : null;
      try { entry.callback(); } catch (e) { report(b, e); } finally {
        if (previousAliases) b.aliases(previousAliases[0], previousAliases[1], false);
        current = previous;
      }
    }
    // The host collects every ended layer of the frame first; a callback may destroy any of them.
    host.animationLayerEnded = function (index, animationLayer) {
      const layer = table[index];
      if (!liveLayer(layer)) return;
      const wrapper = layer.__animationLayers.concat(layer.__dynamicLayers)
        .find(w => animationLayerOwners.get(w).index === animationLayer);
      const list = wrapper && animationEndedCallbacks.get(wrapper);
      if (!list) return;
      for (const entry of list.slice()) {
        if (animationEndedCallbacks.get(wrapper) !== list) return;
        runEndedCallback(entry);
      }
      if (animationEndedCallbacks.get(wrapper) !== list) return;
      if (animationLayerCommand(wrapper, 7) === undefined) animationEndedCallbacks.delete(wrapper);
      else animationEndedCallbacks.set(wrapper, list.filter(entry => !(entry.owner && entry.owner.dead)));
    };
    const materialWrapper = Symbol('materialWrapper');
    function material(fields) {
      if (fields[materialWrapper]) return fields[materialWrapper];
      const wrapper = Object.create(null);
      Object.defineProperty(fields, materialWrapper, { value: wrapper });
      for (const name of Object.keys(fields)) {
        const f = fields[name];
        Object.defineProperty(wrapper, name, accessor(() => f.slot, { rel: 0, type: f.type, angle: f.angle, readonly: f.readonly }));
        owners[f.slot] = wrapper;
      }
      // The host maps any of this pass's constant slots to its material pass.
      const first = Object.keys(fields)[0], slot = first === undefined ? -1 : fields[first].slot;
      Object.defineProperty(wrapper, 'getAnimation', { value(name) { return getAnimation(slot, -1, name); } });
      return wrapper;
    }
    // The material callback compares ASCII paths without slash/dot normalization; do not replace it with
    // Unicode case conversion or object coercion.
    function materialPathSupported(path) {
      if (typeof path !== 'string') return false;
      for (let i = 0; i < path.length; i++) {
        const c = path.charCodeAt(i);
        if (c === 0 || c > 127) return false;
      }
      return true;
    }
    function materialPathEqual(left, right) {
      if (left.length !== right.length) return false;
      for (let i = 0; i < left.length; i++) {
        let a = left.charCodeAt(i), b = right.charCodeAt(i);
        if (a >= 65 && a <= 90) a += 32;
        if (b >= 65 && b <= 90) b += 32;
        if (a !== b) return false;
      }
      return true;
    }
    const EffectProto = {
      executeMaterialFunction(name) {
        if (this == null || owners[this.__s] !== this) return;
        const a = argument(name, 0x200);
        host.executeMaterialFunction(this.__s, a ? a.value : '');
      },
      getMaterial(key) {
        if (!this.__metadataKnown) {
          host.log(1, 'getMaterial is unsupported without resolved effect resource metadata');
          return null;
        }
        const a = argument(key, 8 | 0x200);
        let record;
        if (a && a.type === 8) {
          record = this.__records[a.value];
        } else {
          if (typeof key === 'symbol' || typeof key === 'bigint' || typeof key === 'function') {
            host.log(1, 'getMaterial is unsupported for an unverified argument type');
            return null;
          }
          // The binder's default 0x200 slot: non-int32 inputs select the empty-path
          // default, including missing/null/bool/nonintegral/nonfinite/object inputs. Never String(key).
          const path = a && a.type === 0x200 ? a.value : '';
          if (!materialPathSupported(path)) {
            host.log(1, 'getMaterial is unsupported for NUL or non-ASCII material paths');
            return null;
          }
          for (const candidate of this.__records) {
            if (!candidate.hasMaterial) continue;
            if (path.length === 0) { record = candidate; continue; }
            if (!materialPathSupported(candidate.path)) {
              host.log(1, 'getMaterial is unsupported without verified material path metadata');
              return null;
            }
            if (materialPathEqual(path, candidate.path)) record = candidate;
          }
        }
        // Pure command and out-of-range records return null. A declared missing material is a
        // different case: Windows has a real fallback wrapper, whose state/render consumer is absent here.
        if (!record || !record.hasMaterial) return null;
        const pass = record.pass >= 0 ? this.__passes[record.pass] : null;
        if (!pass) {
          host.log(1, 'getMaterial has no resolved material state consumer; this candidate is unsupported');
          return null;
        }
        return pass[materialWrapper];
      },
      setMaterialProperty(name, value) {
        if (!argument(name, 0x200)) return;
        const a = argument(value, 4 | 8 | 0x10 | 0x20 | 0x40);
        if (!a) return;
        for (const pass of this.__passes) {
          const c = pass[name];
          if (c === undefined) continue;
          if (a.type === 4 || a.type === 8) {
            if (c.type !== 4 && c.type !== 0) continue;
            write(c.slot, c.type, false, c.angle ? Math.fround(a.value * TO_RADIANS) : a.value);
          } else if (a.type === 0x40) { if (c.type === 3) write(c.slot, 3, false, a.value); }
          else if (a.type === 0x20) { if (c.type === 2) write(c.slot, 2, false, a.value); }
          else if (a.type === 0x10) { if (c.type === 1) write(c.slot, 1, false, a.value); }
        }
      },
      getMaterialCount() {
        if (!this.__metadataKnown) host.log(1, 'getMaterialCount is unsupported without resolved effect resource metadata');
        return this.__metadataKnown ? this.__records.length : 0;
      }
    };
    Object.defineProperty(EffectProto, 'visible', accessor(e => e.__s, { rel: 0, type: 6, angle: false }));
    // 1401e00b0: an unresolved or pending parent clears the parent without an error. A string or number second
    // argument names an attachment point, and adjustTransforms follows it; the host answers the kept local.
    function setLayerParent(layer, transform, parent, second, third) {
      if (!liveLayer(layer)) return;
      const attached = typeof second === 'number' || typeof second === 'string';
      let target = resolveLayer(parent) || null;
      if (target && pending.has(target)) target = null;
      const r = host.setParent(layer.__index, target ? target.__index : -1, attached ? second : null,
        (attached ? third : second) === true);
      if (r == null) return;
      layer.__parent = r[0] === 1 && target ? target.__index : -1;
      if (r.length === 10 && transform.origin && transform.angles && transform.scale) {
        write(layer.__base + transform.origin.rel, 2, false, new Vec3(r[1], r[2], r[3]));
        write(layer.__base + transform.angles.rel, 2, false, new Vec3(r[4], r[5], r[6]));
        write(layer.__base + transform.scale.rel, 2, false, new Vec3(r[7], r[8], r[9]));
      }
      if (r[0] === 0 && target) throw new Error('Invalid parent configuration.');
    }
    // The host answer of an attachment point, or undefined for a missing point, puppet or transform owner.
    function attachmentPoint(layer, key) {
      if (!liveLayer(layer)) return;
      const a = argument(key, 8 | 0x200);
      const r = a ? host.attachment(layer.__index, a.value) : null;
      return r == null || r.length === 1 ? undefined : r;
    }
    const LayerProto = {
      getParent() { if (!liveLayer(this)) return; return this.__parent < 0 ? undefined : table[this.__parent]; },
      getChildren() { if (!liveLayer(this)) return; return order.filter(l => l.__parent === this.__index); },
      getAttachmentIndex(name) {
        if (!liveLayer(this) || !argument(name, 0x200)) return;
        const r = host.attachment(this.__index, name);
        return r == null ? undefined : r[0];
      },
      getAttachmentMatrix(key) { const r = attachmentPoint(this, key); return r && new Mat4(r.slice(1, 17)); },
      getAttachmentOrigin(key) { const r = attachmentPoint(this, key); return r && new Vec3(r[13], r[14], r[15]); },
      getAttachmentAngles(key) { const r = attachmentPoint(this, key); return r && new Vec3(r[17], r[18], r[19]); },
      getEffect(key) {
        if (!liveLayer(this)) return;
        const a = argument(key, 8 | 0x200);
        if (!a) return null;
        if (a.type === 8) return this.__effects[a.value] || null;
        return this.__effects.find(e => e.name === a.value) || null;
      },
      getEffectCount() { return liveLayer(this) ? this.__effects.length : undefined; },
      getAnimation(name) { return liveLayer(this) ? getAnimation(-1, this.__index, name) : undefined; },
      getVideoTexture() { return liveLayer(this) ? this.__video : undefined; },
      // 1401df5e0: a zero-argument Mat4 (0x80) copied from vfunc+0x80; the host gives 16 column-major floats.
      getTransformMatrix() {
        if (!liveLayer(this)) return;
        const m = host.transformMatrix(this.__index);
        return m ? new Mat4(m) : undefined;
      }
    };
    const VideoProto = {
      pause() {
        const index = videoOwners.get(this);
        if (index === undefined) {
          host.log(1, 'video.pause is unsupported for an invalid video wrapper');
          return;
        }
        host.pauseVideoTexture(index);
      },
      play() { videoCommand(this, 'play', 0, 0); },
      stop() { videoCommand(this, 'stop', 1, 0); },
      isPlaying() { return videoCommand(this, 'isPlaying', 2, 0) === 1; },
      getCurrentTime() {
        const time = videoCommand(this, 'getCurrentTime', 3, 0);
        return typeof time === 'number' ? Math.fround(time) : 0;
      },
      setCurrentTime(time) {
        const a = argument(time, 4);
        if (a && Number.isFinite(a.value)) videoCommand(this, 'setCurrentTime', 4, a.value);
      },
      addEndedCallback(callback) {
        const index = videoOwners.get(this);
        if (index === undefined) {
          host.log(1, 'video.addEndedCallback is unsupported for an invalid video wrapper');
          return;
        }
        const layer = table[index];
        if (typeof callback !== 'function' || !liveLayer(layer)) return;
        let list = videoEndedCallbacks.get(layer);
        if (!list) videoEndedCallbacks.set(layer, list = []);
        list.push({ owner: current, callback });
      }
    };
    host.videoEnded = function (index) {
      const layer = table[index];
      const list = liveLayer(layer) ? videoEndedCallbacks.get(layer) : undefined;
      if (!list) return;
      for (const entry of list.slice()) runEndedCallback(entry);
      videoEndedCallbacks.set(layer, list.filter(entry => !(entry.owner && entry.owner.dead)));
    };
    host.clearEndedCallbacks = function () {
      videoEndedCallbacks = new WeakMap();
      animationEndedCallbacks = new WeakMap();
    };
    // Command numbers are WPEParityScriptEngine.VideoCommand raw values. A missing consumer yields undefined.
    function videoCommand(video, name, command, value) {
      const index = videoOwners.get(video);
      if (index === undefined) {
        host.log(1, 'video.' + name + ' is unsupported for an invalid video wrapper');
        return undefined;
      }
      return host.videoTextureCommand(index, command, value);
    }
    // 1401e0530 registers void methods with two native Vec3 (0x20) parameters. They use current local slots.
    function orientLayer(layer, originField, anglesField, camera, target, up, yawOnly, smooth, turnSpeed) {
      if (!liveLayer(layer)) return;
      const t = argument(target, 0x20), u = argument(up, 0x20);
      if (!t) { host.log(1, 'lookAt and lookAtYaw are unsupported without a native Vec3 target'); return; }
      if (!originField || !anglesField || originField.type !== 2 || anglesField.type !== 2) {
        host.log(1, 'lookAt and lookAtYaw are unsupported without native local transform fields'); return;
      }
      const s = turnSpeed === undefined ? { value: 360 } : argument(turnSpeed, 4);
      const speed = s ? s.value : NaN;
      if (smooth && !(speed >= 0 && speed < Infinity)) throw new Error('Turn speed must be a finite non-negative number.');
      const origin = read(layer.__base + originField.rel, 2, false), point = t.value;
      const axis = u ? u.value : new Vec3(0, 1, 0);
      let angles = host.lookAtAngles(origin.x, origin.y, origin.z, point.x, point.y, point.z,
        axis.x, axis.y, axis.z, camera ? 1 : 0, yawOnly ? 1 : 0);
      if (!angles) return;
      if (smooth) {
        if (!(speed > 0 && G[0] > 0)) return;
        const c = read(layer.__base + anglesField.rel, 2, false);
        angles = host.turnAngles(c.x, c.y, c.z, angles[0], angles[1], angles[2], speed, G[0]);
      }
      write(layer.__base + anglesField.rel, 2, false, new Vec3(angles[0], angles[1], angles[2]));
    }
    // IImageLayer bones and blend shapes (140211070.c:332-777). Op numbers are WPEParityScriptEngine.PuppetCommand
    // raw values; the host answers null without a puppet or for an unresolved key, which reads as undefined.
    function puppetCommand(layer, op, key, mask, values = []) {
      if (!liveLayer(layer)) return;
      const a = mask ? argument(key, mask) : { value: 0 };
      const r = a ? host.puppetCommand(layer.__index, op, a.value, values) : null;
      return r == null ? undefined : r;
    }
    const boneKey = 8 | 0x200;
    const puppetMethods = {
      getBoneCount() { const r = puppetCommand(this, 0); return r && r[0]; },
      getBoneIndex(name) { const r = puppetCommand(this, 1, name, 0x200); return r && r[0]; },
      getBoneParentIndex(child) { const r = puppetCommand(this, 2, child, boneKey); return r && r[0]; },
      getBoneTransform(bone) { const r = puppetCommand(this, 3, bone, boneKey); return r && new Mat4(r); },
      setBoneTransform(bone, transform) {
        if (transform instanceof Mat4) puppetCommand(this, 4, bone, boneKey, transform.m);
      },
      getLocalBoneTransform(bone) { const r = puppetCommand(this, 5, bone, boneKey); return r && new Mat4(r); },
      setLocalBoneTransform(bone, transform) {
        if (transform instanceof Mat4) puppetCommand(this, 6, bone, boneKey, transform.m);
      },
      getLocalBoneAngles(bone) { const r = puppetCommand(this, 7, bone, boneKey); return r && new Vec3(r[0], r[1], r[2]); },
      setLocalBoneAngles(bone, angles) {
        const a = argument(angles, 0x20);
        if (a) puppetCommand(this, 8, bone, boneKey, [a.value.x, a.value.y, a.value.z]);
      },
      getLocalBoneOrigin(bone) { const r = puppetCommand(this, 9, bone, boneKey); return r && new Vec3(r[0], r[1], r[2]); },
      setLocalBoneOrigin(bone, origin) {
        const a = argument(origin, 0x20);
        if (a) puppetCommand(this, 10, bone, boneKey, [a.value.x, a.value.y, a.value.z]);
      },
      getBlendShapeIndex(name) { const r = puppetCommand(this, 11, name, 0x200); return r && r[0]; },
      getBlendShapeWeight(shape) { const r = puppetCommand(this, 12, shape, boneKey); return r && r[0]; },
      setBlendShapeWeight(shape, weight) {
        const a = argument(weight, 4);
        if (a) puppetCommand(this, 13, shape, boneKey, [a.value]);
      },
      applyBonePhysicsImpulse(bone, linear, angular) {
        const b = argument(bone, boneKey), l = argument(linear, 0x20), a = argument(angular, 0x20);
        if (!liveLayer(this) || !b || !l || !a) return;
        host.bonePhysics(this.__index, b.value, [l.value.x, l.value.y, l.value.z, a.value.x, a.value.y, a.value.z]);
      },
      resetBonePhysicsSimulation(bone) {
        const b = argument(bone, boneKey);
        if (liveLayer(this) && b) host.bonePhysics(this.__index, b.value, []);
      }
    };
    const protos = host.kinds.map((fields, kind) => {
      const proto = Object.create(LayerProto), instance = {}, video = Object.create(VideoProto);
      const origin = fields.find(f => f.name === 'origin'), angles = fields.find(f => f.name === 'angles');
      const transform = { origin, angles, scale: fields.find(f => f.name === 'scale') };
      proto.setParent = function (parent, second, third) { setLayerParent(this, transform, parent, second, third); };
      proto.rotateObjectSpace = function (delta) {
        if (!liveLayer(this)) return;
        const d = argument(delta, 0x20);
        if (!d || !angles || angles.type !== 2) return;
        const a = read(this.__base + angles.rel, 2, false), k = TO_RADIANS;
        const r = host.objectSpaceAngles(a.x, a.y, a.z, Math.fround(d.value.x * k), Math.fround(d.value.y * k),
          Math.fround(d.value.z * k));
        write(this.__base + angles.rel, 2, false, new Vec3(r[0], r[1], r[2]));
      };
      if (kind === host.soundKind) {
        proto.play = function () { if (liveLayer(this)) host.soundCommand(this.__index, 0); };
        proto.stop = function () { if (liveLayer(this)) host.soundCommand(this.__index, 1); };
        proto.pause = function () { if (liveLayer(this)) host.soundCommand(this.__index, 2); };
        proto.isPlaying = function () { return liveLayer(this) ? host.soundCommand(this.__index, 3) : undefined; };
      }
      // IParticleSystem: op numbers are WPEParityScriptEngine.ParticleCommand raw values.
      if (kind === host.particleKind) {
        proto.play = function () { if (liveLayer(this)) host.particleCommand(this.__index, 0, 0); };
        proto.pause = function () { if (liveLayer(this)) host.particleCommand(this.__index, 1, 0); };
        proto.stop = function () { if (liveLayer(this)) host.particleCommand(this.__index, 2, 0); };
        proto.isPlaying = function () {
          if (!liveLayer(this)) return;
          const r = host.particleCommand(this.__index, 3, 0);
          return r == null ? undefined : r === 1;
        };
        proto.emitParticles = function (count) {
          if (!liveLayer(this)) return;
          const a = argument(count, 8);
          if (!a) {
            host.log(1, 'emitParticles is unsupported for a non-int32 count; native argument behavior is not verified');
            return;
          }
          host.particleCommand(this.__index, 4, a.value);
        };
      }
      if (kind === host.imageKind) {
        Object.assign(proto, puppetMethods);
        proto.getTextureAnimation = function () { return liveLayer(this) ? getTextureAnimation(this) : undefined; };
        proto.getAnimationLayerCount = function () { return liveLayer(this) ? puppetAnimationLayers(this).length : undefined; };
        proto.getAnimationLayer = function (key) { return liveLayer(this) ? findAnimationLayer(this, key) : undefined; };
        proto.createAnimationLayer = function (animation, config) {
          return liveLayer(this) ? createAnimationLayer(this, animation, config, false) : undefined;
        };
        proto.playSingleAnimation = function (animation, config) {
          return liveLayer(this) ? createAnimationLayer(this, animation, config, true) : undefined;
        };
        proto.destroyAnimationLayer = function (key) { return liveLayer(this) ? destroyAnimationLayer(this, key) : undefined; };
      }
      proto.lookAt = function (target, up) { orientLayer(this, origin, angles, kind === host.cameraKind, target, up, false); };
      proto.lookAtYaw = function (target, up) { orientLayer(this, origin, angles, kind === host.cameraKind, target, up, true); };
      proto.lookAtSmooth = function (target, turnSpeed, up) {
        orientLayer(this, origin, angles, kind === host.cameraKind, target, up, false, true, turnSpeed);
      };
      proto.lookAtYawSmooth = function (target, turnSpeed, up) {
        orientLayer(this, origin, angles, kind === host.cameraKind, target, up, true, true, turnSpeed);
      };
      for (const f of fields) {
        const target = f.owner === 'instance' ? instance : f.owner === 'video' ? video : proto;
        const receiverAllowed = f.owner === 'instance' || f.owner === 'video' ? undefined : liveLayer;
        Object.defineProperty(target, f.name, accessor(o => o.__base, f, receiverAllowed));
      }
      return { proto, instance, video };
    });
    host.addLayer = function (index, kind, base, parent, effects, baseMaterials, hasVideo, animationLayers) {
      const p = protos[kind];
      const layer = hidden(Object.create(p.proto), { __base: base, __parent: parent, __effects: [], __video: null,
        __animationLayers: [], __dynamicLayers: [] });
      Object.defineProperty(layer, '__index', { value: index });
      if (Object.keys(p.instance).length) Object.defineProperty(layer, 'instance', { value: hidden(Object.create(p.instance), { __base: base }) });
      if (hasVideo && Object.keys(p.video).length) {
        layer.__video = hidden(Object.create(p.video), { __base: base });
        videoOwners.set(layer.__video, index);
      }
      for (const f of host.kinds[kind]) owners[base + f.rel] = f.owner === 'instance' ? layer.instance : f.owner === 'video' ? layer.__video : layer;
      for (const e of effects) {
        const effect = hidden(Object.create(EffectProto), { __s: e.slot, __passes: e.passes,
          __records: e.records, __metadataKnown: e.metadataKnown, name: e.name });
        layer.__effects.push(effect);
        owners[e.slot] = effect;
        for (const pass of e.passes) material(pass);
      }
      for (const pass of baseMaterials) material(pass);
      for (const a of animationLayers) {
        const wrapper = hidden(Object.create(AnimationLayerProto), { __base: a.base });
        animationLayerOwners.set(wrapper, { layer: index, index: a.index });
        for (const f of host.animationLayerFields) owners[a.base + f.rel] = wrapper;
        layer.__animationLayers.push(wrapper);
      }
      table[index] = layer;
      order.push(layer);
      return layer;
    };
    host.setString = function (slot, value, values) {
      S[slot] = values ? { value: values.includes(value) ? value : values[0], values } : value;
    };
    // Flat (slot, value, values) triples.
    host.setStrings = function (entries) {
      for (let i = 0; i < entries.length; i += 3) host.setString(entries[i], entries[i + 1], entries[i + 2]);
    };
    host.getString = function (slot) { return read(slot, 5, false); };
    host.setCommonOrder = function (indices) {
      const members = new Set();
      order.length = 0;
      for (const index of indices) {
        const layer = table[index];
        if (layer !== undefined) { order.push(layer); members.add(layer); }
      }
      for (const layer of pending) if (!members.has(layer)) pending.delete(layer);
    };
    """#

    static let scene = #"""
    // 1816372d0 is shared by scene callbacks; generic native-method masks remain separate.
    function sceneScope(name) {
      if (!current) throw new SyntaxError(name + ' cannot be called from global scope.');
    }
    function resolveLayer(key) {
      if (typeof key === 'number') return order[key | 0] || null;
      if (typeof key === 'string') {
        const named = order.find(layer => layer.name === key);
        // The original bounded probe excludes pending name hits immediately. Number/wrapper pending
        // resolution is a separate branch; do not infer its admission from this observation.
        if (named) return pending.has(named) ? null : named;
        // No leading decimal digit: the native ID parse yields 0, and no layer has ID 0.
        if (!/^[ \t\n\v\f\r]*[+-]?[0-9]/.test(key)) return null;
        // Only canonical nonnegative decimal IDs are supported; never substitute general JS coercion.
        if (!/^(0|[1-9][0-9]*)$/.test(key) || key.length > 10
            || (key.length === 10 && key > '4294967295')) {
          host.log(1, 'scene layer ID parsing is unsupported outside verified canonical decimal IDs');
          return null;
        }
        const layer = table[host.layerIndexByID(key)];
        return layer && order.includes(layer) ? layer : null;
      }
      return key && order.includes(key) ? key : null;
    }
    const solidLayer = 'models/util/solidlayer.json';
    // 181633290.c:552-635: the first directory (case-sensitive) and lowercase extension pick the factory key.
    function createLayerPath(value) {
      // 181633290.c:384-406 strips leading separators; 181653460.c:187-384 moves the path under __workshopId.
      let path = value.replace(/^[\/\\]+/, '');
      const segments = path.split(/[\/\\]/);
      const file = segments[segments.length - 1];
      const extension = file.includes('.') ? file.slice(file.lastIndexOf('.')).toLowerCase() : '';
      const first = segments[0];
      const key = first === 'models' ? (extension === '.json' ? 'image' : 'model') : first === 'particles' ? 'particle'
        : first === 'materials' ? 'sprite' : first === 'sounds' ? 'sound' : null;
      if (key === null) return null;
      if (current.workshopId) {
        const parts = path.split(/[\/\\]+/);
        if (parts[1] === 'workshop') parts.splice(1, 2);
        path = [parts[0], 'workshop', current.workshopId, ...parts.slice(1)].join('/')
          .replace(/\\/g, '/').replace(/\/{2,}/g, '/');
      }
      return JSON.stringify({ [key]: path });
    }
    function createLayerConfig(args) {
      // 181633290.c:771-780
      if (args.length === 0) return JSON.stringify({ image: solidLayer });
      let config = args[0];
      if (modelOwners.has(config)) config = { model: config };
      let text;
      if (typeof config === 'string') {
        // 181633290.c:308-382: a string is a JSON object first, a path otherwise.
        let parsed = null;
        try { parsed = JSON.parse(config); } catch (error) { parsed = null; }
        if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) return createLayerPath(config);
        text = config;
      } else if (config !== null && typeof config === 'object') {
        text = _Internal.stringifyConfig(config);
      } else {
        return null;
      }
      if (typeof text !== 'string') return null;
      const object = JSON.parse(text);
      // 181633290.c:225-282: a colour without any class key is a solid layer.
      const classes = ['model', 'particle', 'sprite', 'image', 'text', 'light', 'sound', 'camera'];
      if (object !== null && typeof object === 'object' && 'color' in object && !classes.some(key => key in object)) {
        object.image = solidLayer;
        return JSON.stringify(object);
      }
      return text;
    }
    const scene = {
      getAnimation(name) { return getAnimation(-1, -2, name); },
      getLayer(key) {
        sceneScope('getLayer');
        return resolveLayer(key);
      },
      getLayerCount() {
        sceneScope('getLayerCount');
        return order.length - pending.size;
      },
      enumerateLayers() {
        sceneScope('enumerateLayers');
        return order.filter(layer => !pending.has(layer));
      },
      getLayerByID(id) {
        if (!argument(id, 0x200)) {
          host.log(1, 'getLayerByID is unsupported for a non-string ID; native argument behavior is not verified');
          return null;
        }
        const layer = table[host.layerIndexByID(id)];
        if (layer && order.includes(layer)) return layer;
        host.log(1, 'getLayerByID found no exact ID; native missing-ID behavior is not verified');
        return null;
      },
      getLayerIndex(key) {
        sceneScope('getLayerIndex');
        return order.filter(layer => !pending.has(layer)).indexOf(resolveLayer(key));
      },
      sortLayer(key, index) {
        sceneScope('sortLayer');
        const layer = resolveLayer(key);
        if (!layer || typeof index !== 'number') return false;
        const position = index | 0;
        if (!host.sortLayer(layer.__index, position)) return false;
        order.splice(order.indexOf(layer), 1);
        // 14018bbd0 interprets the low 32 bits as unsigned, after removing the object itself.
        order.splice(Math.min(position >>> 0, order.length), 0, layer);
        return true;
      },
      getInitialLayerConfig(key) {
        // Native 181634980 deliberately shares destroyLayer's error-name literal.
        sceneScope('destroyLayer');
        const layer = resolveLayer(key);
        const json = layer ? host.initialConfig(layer.__index) : null;
        return json == null ? null : JSON.parse(json);
      },
      createLayer(...args) {
        sceneScope('createLayer');
        // 14018ba00.c:25-27: null once the common scene holds 2048 objects, including pending.
        if (order.length > 2047) return null;
        let position = -1;
        const place = args[1];
        if (typeof place === 'number') {
          position = place >= 0 && place < 4294967296 ? Math.floor(place) : -1;
        } else if (place === 'before' || place === 'after') {
          const own = current.targetLayer ? order.indexOf(current.targetLayer) : -1;
          if (own < 0) return null;
          position = own + (place === 'after' ? 1 : 0);
        } else if (place !== undefined) {
          return null;
        }
        const text = createLayerConfig(args);
        if (text === null) return null;
        const index = host.createLayer(text);
        if (index < 0) return null;
        const layer = table[index];
        if (position >= 0 && host.sortLayer(index, position)) {
          order.splice(order.indexOf(layer), 1);
          order.splice(Math.min(position, order.length), 0, layer);
        }
        return layer;
      },
      duplicateLayer(key) {
        if (!current) throw new SyntaxError('duplicateLayer cannot be called from global scope.');
        const layer = resolveLayer(key);
        const json = layer ? host.initialConfig(layer.__index) : null;
        const index = json == null ? -1 : host.createLayer(json);
        return index < 0 ? null : table[index];
      },
      getActiveCamera() {
        if (!current) throw new SyntaxError('getActiveCamera cannot be called from global scope.');
        const camera = table[host.activeCamera()];
        return liveLayer(camera) ? camera : undefined;
      },
      setActiveCamera(key) {
        if (!current) throw new SyntaxError('setActiveCamera cannot be called from global scope.');
        let camera = null;
        if (key !== null) {
          camera = typeof key === 'string' ? order.find(layer => layer.name === key) : liveLayer(key) ? key : undefined;
          if (!camera) return false;
        }
        return host.setActiveCamera(camera ? camera.__index : -1);
      },
      getPerspectiveCanvas() {
        if (!current) throw new SyntaxError('getPerspectiveCanvas cannot be called from global scope.');
        const c = host.perspectiveCanvas();
        if (!c) return null;
        return { eye: new Vec3(c[0], c[1], c[2]), bottomLeft: new Vec3(c[3], c[4], c[5]),
          bottomRight: new Vec3(c[6], c[7], c[8]), topLeft: new Vec3(c[9], c[10], c[11]), distance: c[12] };
      },
      destroyLayer(key) {
        sceneScope('destroyLayer');
        const layer = resolveLayer(key);
        if (!layer || !host.canDestroyLayer(layer.__index)) return false;
        pending.add(layer);
        return true;
      },
      getCameraTransforms() {
        const t = host.cameraTransforms();
        if (!t) return undefined;
        return { eye: new Vec3(t[0], t[1], t[2]), center: new Vec3(t[3], t[4], t[5]), up: new Vec3(t[6], t[7], t[8]),
          zoom: t[9] };
      },
      // Members that fail the Vec3 or float argument check pass as null, which leaves that root value alone.
      setCameraTransforms(t) {
        if (t === null || typeof t !== 'object') return;
        const vector = v => { const a = argument(v, 0x20); return a ? [a.value.x, a.value.y, a.value.z] : null; };
        const zoom = argument(t.zoom, 4);
        host.setCameraTransforms(vector(t.eye), vector(t.center), vector(t.up), zoom ? zoom.value : null);
      }
    };
    """#
}
