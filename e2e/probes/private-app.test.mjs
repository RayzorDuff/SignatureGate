import assert from 'node:assert/strict';
import {privateApp} from './private-app.mjs';
const original={name:'SignatureGate E2E',slug:'signaturegate-e2e',isPublic:false,id:'a'.repeat(24),workspaceId:'b'.repeat(24)};
const named={...original,name:'SignatureGate PR52 Named E2E',slug:'signaturegate-pr52-named-e2e'};
const scoped={...original,name:'SignatureGate PR52 Scoped E2E',slug:'signaturegate-pr52-scoped-e2e'};
for(const app of [original,named,scoped])privateApp(app,{app:'/app/'+app.slug+'/contributor-functions-test'});
for(const app of [{...named,isPublic:true},{...named,slug:original.slug},{...named,name:'Production'}, {...named,id:'wrong'}])
  assert.throws(()=>privateApp(app,{app:'/app/'+named.slug+'/page'}),/Wrong private/);
assert.throws(()=>privateApp(named,{app:'/app/'+original.slug+'/page'}),/Wrong private/);
console.log('Fixed private app identities, public/name/slug/path mismatch denials passed');
