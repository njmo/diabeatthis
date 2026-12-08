'use strict';
const test=require('node:test');
const assert=require('node:assert/strict');
const {EventEmitter}=require('node:events');
const {createWidgetHttp2Transport}=require('../common/apple_widget_http2.cjs');
const {widgetPushRequest}=require('../common/apple_widget_push.cjs');
const now=1_800_000_000_000;
const request=widgetPushRequest({kind:'iphone',environment:'sandbox',token:'ab'.repeat(32),signalAt:now,now});
function fake(result) {
  let destroyed=false, calls=0;
  const connect=origin=>{
    calls++;
    assert.equal(origin,request.origin);
    const session=new EventEmitter();
    session.destroy=()=>{destroyed=true;};
    session.request=headers=>{
      assert.equal(headers[':method'],'POST');assert.equal(headers[':path'],request.path);
      const stream=new EventEmitter();stream.close=()=>{};
      stream.end=body=>{assert.equal(body,request.body);if(result)queueMicrotask(()=>{
        stream.emit('response',{':status':result.status});
        if(result.body)stream.emit('data',Buffer.from(result.body));
        stream.emit('end');
      });};return stream;
    };
    return session;
  };
  return {connect,destroyed:()=>destroyed,calls:()=>calls};
}
test('HTTP2 transport reduces responses to status and a fixed unregistered reason',async()=>{
  const f=fake({status:410,body:JSON.stringify({reason:'Unregistered',sensitive:'never returned'})});
  assert.deepEqual(await createWidgetHttp2Transport({connect:f.connect})(request),{status:410,reason:'Unregistered'});
  assert.equal(f.destroyed(),true);
});
test('fixed hosts and bounded timeout',async()=>{
  const f=fake(null),send=createWidgetHttp2Transport({connect:f.connect,timeoutMs:10});
  assert.deepEqual(await send({...request,origin:'https://example.invalid'}),{status:0});
  assert.equal(f.calls(),0);
  assert.deepEqual(await send(request),{status:0});
  assert.equal(f.destroyed(),true);
});
