import Foundation
import Observation
import WebKit

/// Script injected into every frame before the page's own code runs. It does not change playback:
/// it only counts how the page feeds media to the player and reports that to the app.
let mediaProbeScript = #"""
(function () {
  if (window.__lcProbe) return;
  window.__lcProbe = true;
  var stats = { frame: location.hostname || "(trống)", mse: {}, net: {}, media: [] };

  function kind(url) {
    if (!url) return "none";
    if (url.indexOf("blob:") === 0) return "blob";
    var u = url.split("?")[0].split("#")[0].toLowerCase();
    var m = u.match(/\.(m3u8|mpd|ts|m4s|m4a|m4v|mp4|webm|aac|mp3)$/);
    return m ? m[1] : "other";
  }
  var nextId = 0;
  function isAudio(m) { m = String(m || "").toLowerCase(); return m.indexOf("audio/") === 0 || m.indexOf("mp4a") >= 0; }
  function send(obj) { try { window.webkit.messageHandlers.lcAudio.postMessage(obj); } catch (e) {} }
  function b64(u8) {
    var s = "";
    for (var i = 0; i < u8.length; i += 0x8000) s += String.fromCharCode.apply(null, u8.subarray(i, i + 0x8000));
    return btoa(s);
  }
  // iOS can decode MP4/AAC for us but not WebM, so tell pages WebM is unsupported and they pick MP4.
  function noWebm(C) {
    if (!C || typeof C.isTypeSupported !== "function") return;
    var orig = C.isTypeSupported.bind(C);
    C.isTypeSupported = function (type) { return /webm/i.test(String(type)) ? false : orig(type); };
  }
  noWebm(window.MediaSource);
  noWebm(window.ManagedMediaSource);
  try {
    var origCan = HTMLMediaElement.prototype.canPlayType;
    HTMLMediaElement.prototype.canPlayType = function (type) { return /webm/i.test(String(type)) ? "" : origCan.apply(this, arguments); };
  } catch (e) {}
  try {
    var mc = navigator.mediaCapabilities;
    if (mc && mc.decodingInfo) {
      var origInfo = mc.decodingInfo.bind(mc);
      mc.decodingInfo = function (cfg) {
        var types = ((cfg && cfg.audio && cfg.audio.contentType) || "") + ((cfg && cfg.video && cfg.video.contentType) || "");
        if (/webm/i.test(types)) return Promise.resolve({ supported: false, smooth: false, powerEfficient: false });
        return origInfo(cfg);
      };
    }
  } catch (e) {}
  function bump(k) { if (k !== "other" && k !== "none") stats.net[k] = (stats.net[k] || 0) + 1; }

  // On iPhone only the Managed* classes are exposed, and they inherit these methods from
  // hidden base prototypes, so find the prototype that really owns the method and patch that.
  function owner(C, name) {
    var p = C && C.prototype;
    while (p && !Object.prototype.hasOwnProperty.call(p, name)) p = Object.getPrototypeOf(p);
    return p;
  }
  function hookSource(C) {
    var proto = owner(C, "addSourceBuffer");
    if (!proto || proto.__lcSourceHooked) return;
    proto.__lcSourceHooked = true;
    var orig = proto.addSourceBuffer;
    proto.addSourceBuffer = function (mime) {
      var sb = orig.apply(this, arguments);
      try {
        sb.__lcMime = String(mime);
        if (!stats.mse[sb.__lcMime]) stats.mse[sb.__lcMime] = { bytes: 0, appends: 0 };
        sb.__lcId = ++nextId;
        sb.__lcAudio = isAudio(mime);
        if (sb.__lcAudio) { this.__lcAudioId = sb.__lcId; send({ kind: "new", id: sb.__lcId, mime: sb.__lcMime }); }
      } catch (e) {}
      return sb;
    };
  }
  function hookBuffer(C) {
    var proto = owner(C, "appendBuffer");
    if (!proto || proto.__lcBufferHooked) return;
    proto.__lcBufferHooked = true;
    var orig = proto.appendBuffer;
    proto.appendBuffer = function (data) {
      try {
        var m = this.__lcMime || "unknown";
        var s = stats.mse[m] || (stats.mse[m] = { bytes: 0, appends: 0 });
        s.bytes += (data && data.byteLength) || 0;
        s.appends += 1;
        if (this.__lcAudio && data) {
          var u8 = data instanceof ArrayBuffer ? new Uint8Array(data) : new Uint8Array(data.buffer, data.byteOffset, data.byteLength);
          send({ kind: "append", id: this.__lcId, offset: this.timestampOffset || 0, data: b64(u8) });
        }
      } catch (e) {}
      return orig.apply(this, arguments);
    };
  }
  function hookAbort(C) {
    var proto = owner(C, "abort");
    if (!proto || proto.__lcAbortHooked) return;
    proto.__lcAbortHooked = true;
    var orig = proto.abort;
    proto.abort = function () {
      try { if (this.__lcAudio) send({ kind: "abort", id: this.__lcId }); } catch (e) {}
      return orig.apply(this, arguments);
    };
  }
  hookAbort(window.SourceBuffer);
  hookAbort(window.ManagedSourceBuffer);
  hookSource(window.MediaSource);
  hookSource(window.ManagedMediaSource);
  hookBuffer(window.SourceBuffer);
  hookBuffer(window.ManagedSourceBuffer);

  // Remember which media source each blob: address stands for, to know which stream a playing video uses.
  var sources = {};
  try {
    var origCreate = URL.createObjectURL;
    URL.createObjectURL = function (obj) {
      var url = origCreate.apply(this, arguments);
      try { if (obj && typeof obj.addSourceBuffer === "function") sources[url] = obj; } catch (e) {}
      return url;
    };
  } catch (e) {}
  function audioIdOf(el) {
    try {
      var ms = (el.srcObject && typeof el.srcObject.addSourceBuffer === "function") ? el.srcObject : sources[el.currentSrc || el.src];
      return (ms && ms.__lcAudioId) || 0;
    } catch (e) { return 0; }
  }

  if (window.fetch) {
    var origFetch = window.fetch;
    window.fetch = function (input) {
      try { bump(kind(typeof input === "string" ? input : (input && input.url) || "")); } catch (e) {}
      return origFetch.apply(this, arguments);
    };
  }
  var origOpen = XMLHttpRequest.prototype.open;
  XMLHttpRequest.prototype.open = function (method, url) {
    try { bump(kind(String(url))); } catch (e) {}
    return origOpen.apply(this, arguments);
  };

  function report() {
    try {
      var list = [];
      var els = document.querySelectorAll("video,audio");
      for (var i = 0; i < els.length && i < 6; i++) {
        var el = els[i];
        var src = el.currentSrc || el.src || "";
        var host = "";
        try { host = src && src.indexOf("blob:") !== 0 ? new URL(src, location.href).hostname : ""; } catch (e) {}
        list.push({ tag: el.tagName.toLowerCase(), kind: kind(src), host: host, paused: !!el.paused, t: Math.floor(el.currentTime || 0) });
      }
      stats.media = list;
      stats.api = { mse: !!window.MediaSource, mms: !!window.ManagedMediaSource };
      stats.hooks = { source: !!(owner(window.ManagedMediaSource || window.MediaSource, "addSourceBuffer") || {}).__lcSourceHooked,
                      buffer: !!(owner(window.ManagedSourceBuffer || window.SourceBuffer, "appendBuffer") || {}).__lcBufferHooked };
      window.webkit.messageHandlers.lcProbe.postMessage(JSON.stringify(stats));
    } catch (e) {}
  }
  setInterval(report, 2000);
  // Playback position of the video being watched, so captions can be shown at the right moment.
  setInterval(function () {
    try {
      var els = document.querySelectorAll("video");
      var pick = null, best = -1;
      for (var i = 0; i < els.length; i++) {
        var el = els[i];
        if (el.paused) continue;
        // Prefer the video whose sound the viewer hears and whose stream we know.
        var score = (audioIdOf(el) ? 2 : 0) + (el.muted || el.volume === 0 ? 0 : 1);
        if (score > best) { best = score; pick = el; }
      }
      if (pick) {
        var audible = !(pick.muted || pick.volume === 0);
        var msg = { kind: "time", t: pick.currentTime, id: audioIdOf(pick), score: best };
        if (!msg.id && audible) {
          // A video played straight from a file address: the app fetches its sound itself.
          var s = pick.currentSrc || pick.src || "";
          if (/^https?:/i.test(s) && kind(s) !== "m3u8") { msg.src = s; msg.ua = navigator.userAgent; }
        }
        send(msg);
      }
    } catch (e) {}
  }, 250);
})();
"""#

/// Turns one frame's probe report (JSON) into lines for the diagnostics section.
func probeSummaryLines(fromJSON json: String) -> [String] {
    guard let data = json.data(using: .utf8),
          let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
    var lines: [String] = []
    let media = root["media"] as? [[String: Any]] ?? []
    for m in media {
        let kind = m["kind"] as? String ?? "?"
        let how: String
        switch kind {
        case "blob": how = "nạp qua JavaScript (MSE)"
        case "m3u8": how = "HLS gốc của iOS"
        case "mp4", "m4v", "m4a", "mp3", "aac", "webm": how = "file \(kind) trực tiếp"
        case "none": how = "chưa có nguồn"
        default: how = "nguồn khác"
        }
        let host = (m["host"] as? String).flatMap { $0.isEmpty ? nil : " từ \($0)" } ?? ""
        let state = (m["paused"] as? Bool ?? true) ? "dừng" : "đang phát"
        lines.append("\(m["tag"] as? String ?? "video"): \(how)\(host), \(state), giây \(m["t"] as? Int ?? 0)")
    }
    let mse = root["mse"] as? [String: [String: Any]] ?? [:]
    for mime in mse.keys.sorted() {
        let bytes = mse[mime]?["bytes"] as? Int ?? 0
        let appends = mse[mime]?["appends"] as? Int ?? 0
        lines.append("MSE \(mime): \(bytes / 1024) KB, \(appends) lần nạp")
    }
    let net = root["net"] as? [String: Int] ?? [:]
    if !net.isEmpty {
        lines.append("Tải qua JavaScript: " + net.keys.sorted().map { "\($0)×\(net[$0] ?? 0)" }.joined(separator: ", "))
    }
    if let api = root["api"] as? [String: Bool] {
        lines.append("API: MediaSource \(api["mse"] == true ? "có" : "không"), ManagedMediaSource \(api["mms"] == true ? "có" : "không")")
    }
    if let hooks = root["hooks"] as? [String: Bool] {
        lines.append("Móc: addSourceBuffer \(hooks["source"] == true ? "có" : "không"), appendBuffer \(hooks["buffer"] == true ? "có" : "không")")
    }
    return lines
}

/// Collects probe reports from every frame of the current page.
@MainActor
@Observable
final class MediaProbe: NSObject, WKScriptMessageHandler {
    /// Frame host name -> summary lines, only for frames that have media or MSE activity.
    var frames: [String: [String]] = [:]

    func install(in controller: WKUserContentController) {
        controller.addUserScript(WKUserScript(source: mediaProbeScript, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
        controller.add(self, contentWorld: .page, name: "lcProbe")
    }

    func reset() { frames = [:] }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let json = message.body as? String,
              let data = json.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let frame = root["frame"] as? String ?? "?"
        let hasMedia = !((root["media"] as? [Any]) ?? []).isEmpty || !((root["mse"] as? [String: Any]) ?? [:]).isEmpty
        if hasMedia {
            let lines = probeSummaryLines(fromJSON: json)
            if frames[frame] != lines { rlog("probe \(frame): " + lines.joined(separator: " ; ")) }
            frames[frame] = lines
        }
    }
}
