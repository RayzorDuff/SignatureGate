import assert from 'node:assert/strict';
import {executedActionId} from './execution-request.mjs';
const id='a'.repeat(24);
assert.equal(executedActionId(JSON.stringify({actionId:id})),id);
assert.equal(executedActionId('--boundary\r\nContent-Disposition: form-data; name="executeActionDTO"\r\n\r\n'+JSON.stringify({actionId:id})+'\r\n--boundary--'),id);
assert.equal(executedActionId('{"actionId" : "'+id+'"}'),id);
for(const body of [undefined,'{"otherId":"'+id+'"}','{"actionId":"wrong"}'])assert.equal(executedActionId(body),undefined);
console.log('Native JSON/multipart execution identity parsing and missing/invalid cases passed');
