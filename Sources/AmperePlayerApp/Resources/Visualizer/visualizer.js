// Ampere native MilkDrop host.
//
// Runs Butterchurn inside a
// WKWebView and drives it from the native audio tap. Butterchurn's `render()`
// accepts an `audioLevels` object containing time-domain byte arrays, so no
// Web Audio graph or media plumbing is required: the native side computes the
// 1024-sample time-domain window and pushes it here every frame.
(function () {
  "use strict";

  var SAMPLE_COUNT = 1024; // Butterchurn's expected time-domain window.
  var FRAME_BYTES = SAMPLE_COUNT * 3; // mono + left + right

  var canvas = document.getElementById("viz");
  var audioContext = null;
  var visualizer = null;
  var builtinPresets = {};
  var customPresets = {};
  var presets = {};
  var presetNames = [];
  var ready = false;

  // Preallocated frame buffers reused for every render to avoid per-frame GC.
  var frame = new Uint8Array(FRAME_BYTES);
  var hasAudio = false;
  var playing = false;
  var running = false;
  var rafId = 0;
  var lastRenderTime = 0;
  // Cap WebGL2 rendering to ~30 fps so ProMotion (120 Hz) displays don't burn
  // 4x the CPU/GPU rendering MilkDrop shaders while streaming in the background.
  var MIN_FRAME_MS = 32;

  function clamp(v, lo, hi) {
    return v < lo ? lo : v > hi ? hi : v;
  }

  function decodeBase64Into(b64, target) {
    var binary = atob(b64);
    var n = Math.min(binary.length, target.length);
    for (var i = 0; i < n; i++) {
      target[i] = binary.charCodeAt(i);
    }
    return n;
  }

  // Draw at device pixels so fullscreen stays sharp, but stop at 2048 on the
  // long edge. Beyond that Butterchurn's extra full-size copies grow quickly
  // and a Retina fullscreen buffer is larger than the presets can use.
  var MAX_RENDER_EDGE = 2048;

  function renderSize() {
    var dpr = Math.min(window.devicePixelRatio || 1, 2);
    var cssWidth = canvas.clientWidth || window.innerWidth;
    var cssHeight = canvas.clientHeight || window.innerHeight;
    var w = Math.max(1, Math.floor(cssWidth * dpr));
    var h = Math.max(1, Math.floor(cssHeight * dpr));
    var edge = Math.max(w, h);
    if (edge > MAX_RENDER_EDGE) {
      var fit = MAX_RENDER_EDGE / edge;
      w = Math.max(1, Math.floor(w * fit));
      h = Math.max(1, Math.floor(h * fit));
    }
    return { w: w, h: h };
  }

  function resizeCanvas() {
    var size = renderSize();
    if (canvas.width === size.w && canvas.height === size.h) return;

    canvas.width = size.w;
    canvas.height = size.h;
    if (visualizer) {
      try {
        visualizer.setRendererSize(size.w, size.h, {
          pixelRatio: 1,
          textureRatio: 1,
        });
      } catch (err) {
        console.error("setRendererSize failed:", err);
      }
    }
  }

  function renderLoop(now) {
    if (!running) return;
    if (visualizer && !document.hidden && (!lastRenderTime || now - lastRenderTime >= MIN_FRAME_MS)) {
      lastRenderTime = now;
      try {
        if (hasAudio) {
          visualizer.render({
            audioLevels: {
              timeByteArray: frame.subarray(0, SAMPLE_COUNT),
              timeByteArrayL: frame.subarray(SAMPLE_COUNT, SAMPLE_COUNT * 2),
              timeByteArrayR: frame.subarray(SAMPLE_COUNT * 2, SAMPLE_COUNT * 3),
            },
          });
        } else {
          visualizer.render();
        }
      } catch (err) {
        // A malformed preset should never take the whole visualizer down.
        console.error("butterchurn render failed:", err);
      }
    }
    rafId = requestAnimationFrame(renderLoop);
  }

  // Rendering only runs while audio is playing, so an idle window shows the
  // native scope instead of an endlessly animating preset (and burns no CPU).
  function startLoop() {
    if (running) return;
    running = true;
    lastRenderTime = 0;
    rafId = requestAnimationFrame(renderLoop);
  }

  function stopLoop() {
    running = false;
    if (rafId) {
      cancelAnimationFrame(rafId);
      rafId = 0;
    }
  }

  function boot() {
    if (ready) return;

    // Both bundles are webpack UMD builds of ES modules, so the usable API sits
    // on `.default` rather than the module namespace itself.
    var butterchurnModule =
      typeof butterchurn !== "undefined" && butterchurn ? butterchurn : null;
    var presetsModule =
      typeof butterchurnPresets !== "undefined" && butterchurnPresets ? butterchurnPresets : null;
    var engine = butterchurnModule && (butterchurnModule.default || butterchurnModule);
    var presetLibrary = presetsModule && (presetsModule.default || presetsModule);

    if (
      !engine ||
      !presetLibrary ||
      typeof engine.createVisualizer !== "function" ||
      typeof presetLibrary.getPresets !== "function"
    ) {
      console.error("butterchurn assets failed to load");
      return;
    }

    try {
      var AC = window.AudioContext || window.webkitAudioContext;
      audioContext = new AC();
      // The context is only required so Butterchurn can construct its internal
      // audio processor; it never produces sound. Resume it where allowed.
      if (audioContext.state === "suspended" && audioContext.resume) {
        audioContext.resume().catch(function () {});
      }

      builtinPresets = presetLibrary.getPresets();
      rebuildPresetList();

      resizeCanvas();
      // Claim the WebGL2 context before Butterchurn does. A later getContext
      // for the same canvas returns this one, so the preset renderer keeps the
      // high-performance GPU instead of a software fallback.
      var gl = canvas.getContext("webgl2", {
        alpha: false,
        antialias: false,
        depth: false,
        stencil: false,
        premultipliedAlpha: false,
        powerPreference: "high-performance",
        failIfMajorPerformanceCaveat: false,
      });
      if (gl) {
        var info = gl.getExtension("WEBGL_debug_renderer_info");
        var renderer = info
          ? gl.getParameter(info.UNMASKED_RENDERER_WEBGL)
          : gl.getParameter(gl.RENDERER);
        console.log("visualizer gpu: " + renderer);
      } else {
        console.warn("webgl2 unavailable; butterchurn will try its own context");
      }
      visualizer = engine.createVisualizer(audioContext, canvas, {
        width: canvas.width,
        height: canvas.height,
        pixelRatio: 1,
        textureRatio: 1,
      });

      visualizer.loadPreset(presets[presetNames[0]], 0);
      ready = true;
      window.__ampereVisualizerReady = true;
      console.log("butterchurn ready with " + presetNames.length + " presets");
      if (playing) startLoop();
    } catch (err) {
      console.error("butterchurn init failed:", err);
    }
  }

  // Layout changes (window resize, fullscreen, compact mode) are rare compared
  // with frames, so observe them instead of measuring the canvas every render.
  if (typeof ResizeObserver !== "undefined") {
    new ResizeObserver(resizeCanvas).observe(canvas);
  }
  window.addEventListener("resize", resizeCanvas);

  // ---- Native bridge ------------------------------------------------------

  // Push a base64-encoded 3 x 1024 byte time-domain frame (mono | left | right).
  window.amperePushAudio = function (base64) {
    if (!ready) return;
    try {
      decodeBase64Into(base64, frame);
      hasAudio = true;
    } catch (err) {
      /* ignore malformed frame */
    }
  };

  // Tell the visualizer the transport stopped so it can freeze and let the
  // native idle scope take over.
  window.ampereSetPlaying = function (value) {
    playing = !!value;
    hasAudio = !!value && hasAudio;
    if (!ready) return;
    if (playing) {
      startLoop();
    } else {
      stopLoop();
    }
  };

  function rebuildPresetList() {
    var merged = {};
    var builtinKeys = Object.keys(builtinPresets).sort(function (a, b) {
      return a.localeCompare(b);
    });
    var customKeys = Object.keys(customPresets).sort(function (a, b) {
      return a.localeCompare(b);
    });
    var i;
    for (i = 0; i < builtinKeys.length; i++) {
      merged[builtinKeys[i]] = builtinPresets[builtinKeys[i]];
    }
    for (i = 0; i < customKeys.length; i++) {
      merged[customKeys[i]] = customPresets[customKeys[i]];
    }
    presets = merged;
    // Custom presets appear first so imported visualizers are easy to find.
    var seen = {};
    var names = [];
    for (i = 0; i < customKeys.length; i++) {
      seen[customKeys[i]] = true;
      names.push(customKeys[i]);
    }
    for (i = 0; i < builtinKeys.length; i++) {
      if (!seen[builtinKeys[i]]) {
        names.push(builtinKeys[i]);
      }
    }
    presetNames = names;
  }

  window.ampereSetCustomPresets = function (base64JSON) {
    try {
      var binary = atob(base64JSON);
      var bytes = new Uint8Array(binary.length);
      for (var i = 0; i < binary.length; i++) {
        bytes[i] = binary.charCodeAt(i);
      }
      var jsonStr = new TextDecoder("utf-8").decode(bytes);
      var parsed = JSON.parse(jsonStr);
      if (parsed && typeof parsed === "object") {
        customPresets = parsed;
        rebuildPresetList();
      }
    } catch (err) {
      console.error("ampereSetCustomPresets failed:", err);
    }
    return JSON.stringify(presetNames);
  };

  window.amperePresetNamesJSON = function () {
    return JSON.stringify(presetNames);
  };

  window.ampereLoadPreset = function (index, blendSeconds) {
    if (!ready || !presetNames.length) return;
    var i = clamp(index | 0, 0, presetNames.length - 1);
    try {
      visualizer.loadPreset(presets[presetNames[i]], blendSeconds || 0);
    } catch (err) {
      console.error("loadPreset failed:", err);
    }
  };

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", boot);
  } else {
    boot();
  }
})();
