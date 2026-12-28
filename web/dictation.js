(() => {
  const Speech = window.SpeechRecognition;
  const desktop = navigator.userAgentData?.mobile === false &&
    ['Windows', 'macOS', 'Linux', 'Chrome OS'].includes(navigator.userAgentData.platform) &&
    !/Android|Mobile|iPhone|iPad/i.test(navigator.userAgent);
  window.funfleetCanDictate = Boolean(isSecureContext && desktop &&
    typeof Speech?.available === 'function' && 'processLocally' in Speech.prototype);
  let active;
  function cancel() {
    const previous = active;
    active = null;
    previous?.recognizer?.abort();
  }
  window.funfleetCancelDictation = cancel;
  window.funfleetStopDictation = () => {
    if (active?.recognizer) active.recognizer.stop();
    else active?.finish('', '已取消听写');
  };
  window.funfleetStartDictation = async (callback) => {
    cancel();
    const session = active = {
      finish(text, error) {
        if (active !== session) return;
        active = null;
        callback(text, error, true);
      }
    };
    try {
      const lang = navigator.language;
      if (!window.funfleetCanDictate ||
          await Speech.available({langs: [lang], processLocally: true}) !== 'available') {
        session.finish('', '本机缺少可用语言包，请检查浏览器语言设置。');
        return;
      }
      if (session !== active) return;
      const recognition = session.recognizer = new Speech();
      recognition.lang = lang;
      recognition.processLocally = true;
      if (recognition.processLocally !== true) throw new Error();
      recognition.continuous = true;
      recognition.interimResults = true;
      let finalText = '';
      recognition.onresult = event => {
        if (session !== active) return;
        const results = Array.from(event.results);
        finalText = results.filter(r => r.isFinal).map(r => r[0].transcript).join('');
        callback(results.map(r => r[0].transcript).join(''), '', false);
      };
      recognition.onerror = () => session.finish('', '本机听写失败，请检查麦克风权限和语言包。');
      recognition.onend = () => session.finish(finalText, finalText ? '' : '未识别到语音');
      recognition.start();
    } catch {
      session.finish('', '无法启动本机听写');
    }
  };
  document.addEventListener('visibilitychange', () => {
    if (document.hidden && active) {
      const recognizer = active.recognizer;
      active.finish('', '已取消后台听写');
      recognizer?.abort();
    }
  });
})();

(() => {
  const mimeType = 'audio/webm;codecs=opus';
  window.funfleetCanRecord = Boolean(isSecureContext && navigator.mediaDevices?.getUserMedia &&
    window.MediaRecorder?.isTypeSupported(mimeType));
  let active;
  window.funfleetStopRecording = discard => {
    const session = active;
    if (!session) return;
    if (discard) session.finish(null);
    else if (session.recorder?.state === 'recording') session.recorder.stop();
  };
  window.funfleetRecord = ready => new Promise((resolve, reject) => {
    if (active || !window.funfleetCanRecord || document.hidden) return reject(new Error());
    const session = active = {
      finish(bytes, error) {
        if (active !== session) return;
        active = null;
        clearTimeout(session.timer);
        session.stream?.getTracks().forEach(track => track.stop());
        if (error) reject(error);
        else resolve(bytes);
      }
    };
    navigator.mediaDevices.getUserMedia({audio:true}).then(stream => {
      if (active !== session) {
        stream.getTracks().forEach(track => track.stop());
        return;
      }
      session.stream = stream;
      const recorder = session.recorder = new MediaRecorder(stream, {mimeType});
      recorder.onerror = event => session.finish(null, event.error || new Error());
      recorder.ondataavailable = async ({data}) => {
        if (active !== session) return;
        try {
          if (!data.size || data.size > 25 * 1024 * 1024) throw new Error();
          session.finish(new Uint8Array(await data.arrayBuffer()));
        } catch (error) { session.finish(null, error); }
      };
      recorder.start();
      session.timer = setTimeout(() => window.funfleetStopRecording(false), 60000);
      ready();
    }).catch(error => session.finish(null, error));
  });
  document.addEventListener('visibilitychange', () => {
    if (document.hidden) window.funfleetStopRecording(true);
  });
  window.addEventListener('pagehide', () => window.funfleetStopRecording(true));
})();
