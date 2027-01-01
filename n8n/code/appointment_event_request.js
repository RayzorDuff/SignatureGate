// Read a signed Tymeslot delivery. The next node computes the HMAC over these exact bytes.
// SIGNATUREGATE_TYMESLOT_WEBHOOKS is private JSON: {"<Tymeslot webhook id>":"<its security token>"}.
const reject = (status, error) => [{ json: { accepted: false, status, error } }];
const item = $input.first();
const headers = item.json.headers || {};
let webhooks;
try { webhooks = JSON.parse($env.SIGNATUREGATE_TYMESLOT_WEBHOOKS || ''); } catch (error) { webhooks = null; }
if (!webhooks || typeof webhooks !== 'object' || Array.isArray(webhooks)) return reject(503, 'Appointment webhook is not configured');

// 503, not 401: the sender retries for hours, so a token changed on one side first loses nothing.
const token = String(headers['x-tymeslot-token'] || '');
const key = Object.keys(webhooks).find(id => token && webhooks[id] === token);
if (!key) return reject(503, 'Webhook token is not in the current configuration');

const signature = /^t=(\d{1,12}),v1=([0-9a-f]{64})$/.exec(String(headers['x-tymeslot-signature'] || ''));
if (!signature) return reject(401, 'Signature required');
// Every genuine retry is signed again, so an old timestamp is a replay or a wrong clock.
if (Math.abs(Date.now() / 1000 - Number(signature[1])) > 300) return reject(425, 'Signature timestamp is outside five minutes');
const delivery = String(headers['x-tymeslot-delivery-id'] || '');

const body = (await this.helpers.getBinaryDataBuffer(0, 'data')).toString('utf8');
if (body.length > 1000000) return reject(413, 'Event is too large');
return [{ json: { accepted: true, webhook_key: key, delivery_id: delivery, signature: signature[2], body, signing_input: signature[1] + '.' + body } }];
