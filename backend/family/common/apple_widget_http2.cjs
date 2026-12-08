'use strict';
const http2 = require('node:http2');

const allowed = new Set(['https://api.push.apple.com','https://api.sandbox.push.apple.com']);

// Only invoked by the configured WidgetKit sender. No arbitrary URL, redirect,
// or response/body logging. One bounded connection per request; Cloud Functions
// may later pool only the same fixed host after observing real load.
function createWidgetHttp2Transport({connect = http2.connect, timeoutMs = 7_000} = {}) {
  if (!Number.isInteger(timeoutMs) || timeoutMs <= 0 || timeoutMs > 10_000) throw new Error('Invalid APNs timeout');
  return request => new Promise(resolve => {
    if (!allowed.has(request?.origin) || !/^\/3\/device\/(?:[0-9a-f]{2}){16,128}$/.test(request?.path ?? '') ||
        request.body !== '{"aps":{"content-changed":true}}') { resolve({status:0}); return; }
    let session, stream, timer, done=false, status=0, chunks=[], length=0;
    function finish(result) {
      if (done) return;
      done=true; clearTimeout(timer);
      try { stream?.close(); } catch (_) {}
      try { session?.destroy(); } catch (_) {}
      resolve(result);
    }
    timer=setTimeout(()=>finish({status:0}),timeoutMs);
    try {
      session=connect(request.origin);
      session.on('error',()=>finish({status:0}));
      session.on('goaway',()=>finish({status:0}));
      stream=session.request({':method':'POST',':path':request.path,...request.headers});
      stream.on('error',()=>finish({status:0}));
      stream.on('aborted',()=>finish({status:0}));
      stream.on('response',headers=>{ status=Number(headers[':status']) || 0; });
      stream.on('data',chunk=>{
        length+=chunk.length;
        if(length>4096) { finish({status:0}); return; }
        chunks.push(chunk);
      });
      stream.on('end',()=>{
        let reason;
        if(status===410) { try { if(JSON.parse(Buffer.concat(chunks).toString()).reason==='Unregistered') reason='Unregistered'; } catch (_) {} }
        finish({status,reason});
      });
      stream.end(request.body);
    } catch (_) { finish({status:0}); }
  });
}
module.exports={createWidgetHttp2Transport};
