/// Receiver page for smart TVs without the SpanCast app (Samsung Tizen,
/// LG webOS, ...). The TV's own browser opens `http://<sender-ip>:8788/tv`,
/// served by the *sending* device on the local network: nothing goes over the
/// internet and nothing is installed on the TV.
///
/// The page joins the signaling server as a receiver, shows the 6-digit code
/// (typed on the sending device), answers the WebRTC offer and plays the
/// stream full screen. The JavaScript avoids async/await, arrow functions,
/// `let`/`const` and other newer syntax so that older TV browsers (Chromium
/// 53+ on webOS 4 / Tizen 4) can run it.
const String tvReceiverHtml = r'''<!DOCTYPE html>
<html lang="tr">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>SpanCast TV</title>
<style>
  html, body { margin: 0; padding: 0; height: 100%; background: #0a0f1e; color: #fff;
    font-family: "Segoe UI", Roboto, Arial, sans-serif; overflow: hidden; }
  #wait { position: absolute; top: 0; left: 0; right: 0; bottom: 0; display: -webkit-box; display: flex;
    -webkit-box-orient: vertical; flex-direction: column; -webkit-box-align: center; align-items: center;
    -webkit-box-pack: center; justify-content: center; text-align: center; }
  .logo { font-size: 34px; font-weight: 800; letter-spacing: 1px; margin-bottom: 30px; color: #22d3ee; }
  .title { font-size: 38px; font-weight: 700; margin-bottom: 10px; }
  .hint { font-size: 22px; color: #94a3b8; margin-bottom: 34px; }
  .pin span { display: inline-block; width: 84px; height: 104px; line-height: 104px; margin: 0 7px;
    font-size: 64px; font-weight: 800; background: #1c2540; border: 2px solid rgba(34,211,238,.45);
    border-radius: 16px; }
  .status { margin-top: 34px; font-size: 22px; color: #34d399; min-height: 30px; }
  .err { color: #fbbf24; }
  #video { position: absolute; top: 0; left: 0; width: 100%; height: 100%; background: #000;
    object-fit: contain; display: none; }
  #toast { position: absolute; left: 50%; bottom: 40px; -webkit-transform: translateX(-50%); transform: translateX(-50%);
    background: rgba(0,0,0,.75); padding: 14px 26px; border-radius: 30px; font-size: 22px; display: none; }
</style>
</head>
<body>
<div id="wait">
  <div class="logo">SpanCast</div>
  <div class="title">Bu ekrana yansıtın</div>
  <div class="hint">Gönderen cihazda bu kodu girin</div>
  <div class="pin" id="pin"><span>-</span><span>-</span><span>-</span><span>-</span><span>-</span><span>-</span></div>
  <div class="status" id="status">Bağlanıyor...</div>
</div>
<video id="video" autoplay playsinline></video>
<div id="toast"></div>
<script>
(function () {
  var ws = null, pc = null, senderId = null, toastTimer = null;
  var video = document.getElementById('video');
  var waitBox = document.getElementById('wait');
  var statusEl = document.getElementById('status');

  function setStatus(text, isError) {
    statusEl.textContent = text;
    statusEl.className = isError ? 'status err' : 'status';
  }

  function toast(text, ms) {
    var t = document.getElementById('toast');
    t.textContent = text;
    t.style.display = 'block';
    if (toastTimer) clearTimeout(toastTimer);
    if (ms) toastTimer = setTimeout(function () { t.style.display = 'none'; }, ms);
  }

  function hideToast() { document.getElementById('toast').style.display = 'none'; }

  function showPin(pin) {
    var html = '';
    for (var i = 0; i < pin.length; i++) html += '<span>' + pin.charAt(i) + '</span>';
    document.getElementById('pin').innerHTML = html;
  }

  function send(obj) {
    if (ws && ws.readyState === 1) ws.send(JSON.stringify(obj));
  }

  function showWaiting() {
    video.style.display = 'none';
    try { video.pause(); } catch (e) {}
    video.srcObject = null;
    waitBox.style.display = '';
    hideToast();
  }

  function showVideo() {
    waitBox.style.display = 'none';
    video.style.display = 'block';
    // Sound needs permission on many TV browsers: try with sound first.
    video.muted = false;
    var p = video.play();
    if (p && p.catch) {
      p.catch(function () {
        video.muted = true;
        video.play();
        toast('Sesi açmak ve tam ekran için kumandada OK tuşuna basın');
      });
    }
    keepAwake();
  }

  function closePeer() {
    if (pc) { try { pc.close(); } catch (e) {} }
    pc = null;
    senderId = null;
  }

  function handleOffer(from, payload) {
    closePeer();
    senderId = from;
    var config = { iceServers: [] };
    try { pc = new RTCPeerConnection(config); }
    catch (e) { setStatus('Bu TV tarayıcısı canlı görüntüyü desteklemiyor.', true); return; }

    var stream = null;
    pc.onicecandidate = function (ev) {
      if (ev.candidate) {
        send({ type: 'ice', to: senderId, payload: {
          candidate: ev.candidate.candidate, sdpMid: ev.candidate.sdpMid, sdpMLineIndex: ev.candidate.sdpMLineIndex } });
      }
    };
    var attach = function (s) {
      if (stream === s) return;
      stream = s;
      video.srcObject = s;
      showVideo();
    };
    if ('ontrack' in pc) {
      pc.ontrack = function (ev) {
        if (ev.streams && ev.streams[0]) { attach(ev.streams[0]); return; }
        if (!stream) { stream = new MediaStream(); video.srcObject = stream; showVideo(); }
        stream.addTrack(ev.track);
      };
    } else {
      pc.onaddstream = function (ev) { attach(ev.stream); };
    }
    pc.oniceconnectionstatechange = function () {
      if (!pc) return;
      var st = pc.iceConnectionState;
      if (st === 'failed') { setStatus('Bağlantı kurulamadı. Aynı Wi-Fi ağında mısınız?', true); showWaiting(); }
      if (st === 'disconnected') toast('Bağlantı zayıf...', 3000);
    };

    pc.setRemoteDescription(new RTCSessionDescription({ type: payload.type, sdp: payload.sdp }))
      .then(function () { return pc.createAnswer(); })
      .then(function (answer) { return pc.setLocalDescription(answer).then(function () { return answer; }); })
      .then(function (answer) {
        send({ type: 'answer', to: senderId, payload: { sdp: answer.sdp, type: answer.type } });
        setStatus('Görüntü geliyor...');
      })
      .catch(function (e) { setStatus('Hata: ' + (e && e.message ? e.message : e), true); });
  }

  function connect() {
    var proto = location.protocol === 'https:' ? 'wss://' : 'ws://';
    ws = new WebSocket(proto + location.host + '/ws?role=receiver');
    ws.onopen = function () { setStatus('Hazır · Bağlantı bekleniyor'); };
    ws.onmessage = function (ev) {
      var m;
      try { m = JSON.parse(ev.data); } catch (e) { return; }
      if (m.type === 'pin' && m.pin) { showPin(m.pin); }
      else if (m.type === 'joined') { setStatus((m.name || 'Cihaz') + ' bağlanıyor...'); }
      else if (m.type === 'offer' && m.payload) { handleOffer(m.from, m.payload); }
      else if (m.type === 'ice' && m.payload && pc && m.from === senderId) {
        if (m.payload.candidate) {
          var r = pc.addIceCandidate(new RTCIceCandidate(m.payload));
          if (r && r.catch) r.catch(function () {});
        }
      }
      else if (m.type === 'left' && m.from === senderId) {
        closePeer();
        showWaiting();
        setStatus('Yayın bitti · Yeni bağlantı bekleniyor');
      }
    };
    ws.onclose = function () {
      closePeer();
      showWaiting();
      setStatus('Gönderen cihaza ulaşılamıyor, tekrar deneniyor...', true);
      setTimeout(connect, 3000);
    };
  }

  // OK / Enter / click: sound on + full screen (needs a user gesture on TVs).
  function onUserAction() {
    if (video.style.display === 'none') return;
    video.muted = false;
    video.play();
    hideToast();
    var el = document.documentElement;
    var fs = el.requestFullscreen || el.webkitRequestFullscreen;
    if (fs && !(document.fullscreenElement || document.webkitFullscreenElement)) {
      try { fs.call(el); } catch (e) {}
    }
  }
  document.addEventListener('keydown', function (e) {
    if (e.keyCode === 13 || e.keyCode === 32) onUserAction();
  });
  document.addEventListener('click', onUserAction);

  // Stop the TV screensaver while a stream is shown (where supported).
  var wakeLock = null;
  function keepAwake() {
    if (navigator.wakeLock && !wakeLock) {
      navigator.wakeLock.request('screen').then(function (l) { wakeLock = l; l.onrelease = function () { wakeLock = null; }; })
        .catch(function () {});
    }
  }

  if (!window.RTCPeerConnection || !window.WebSocket) {
    setStatus('Bu TV tarayıcısı canlı görüntüyü desteklemiyor. SpanCast uygulamasını veya ekran yansıtmayı kullanın.', true);
  } else {
    connect();
  }
})();
</script>
</body>
</html>
''';
