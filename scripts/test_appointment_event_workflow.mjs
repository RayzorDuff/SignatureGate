// Tymeslot appointment events (#50). Synthetic people and bookings only; no network.
//
// Walks the committed n8n graph, runs its real Code bodies and query, and records events in a throwaway
// database that this script creates and drops. Needs psql/createdb/dropdb and the usual PG* variables
// pointing at a disposable server. Payloads follow Tymeslot v1.48.1 (Webhooks.PayloadBuilder and sign/3).
import fs from 'node:fs';
import vm from 'node:vm';
import assert from 'node:assert/strict';
import {createHmac} from 'node:crypto';
import {spawn, spawnSync} from 'node:child_process';

const read = path => fs.readFileSync(new URL('../' + path, import.meta.url), 'utf8');
const workflow = JSON.parse(read('n8n/workflows/SignatureGate - Tymeslot - Appointment Events.json'));
const nodes = Object.fromEntries(workflow.nodes.map(node => [node.name, node]));
assert.equal(nodes['Code - Read Signed Event'].parameters.jsCode, read('n8n/code/appointment_event_request.js'));
assert.equal(nodes['Code - Verify And Minimize'].parameters.jsCode, read('n8n/code/appointment_event_normalize.js'));
assert.equal(workflow.active, false, 'activation is an operator decision');
assert.deepEqual(workflow.pinData, {});
assert.equal(workflow.settings.saveDataSuccessExecution, 'none');
assert.equal(workflow.settings.saveDataErrorExecution, 'none', 'payloads and bearer links must not stay in execution history');
assert.equal(nodes['Webhook - Tymeslot Event'].parameters.options.rawBody, true, 'the signature covers the raw bytes');
assert.ok(!workflow.nodes.some(node => node.type.includes('httpRequest')), 'ingest never calls out');

const database = `signaturegate_appointments_synthetic_${process.pid}`;
function run(command, args, input) {
  const result = spawnSync(command, args, {input, encoding: 'utf8', maxBuffer: 64 * 1024 * 1024});
  if (result.error) throw result.error;
  if (result.status !== 0) throw new Error(`${command} failed: ${result.stderr}`);
  return result.stdout.trim();
}
const psqlArgs = ['-X', '-q', '-t', '-A', '-v', 'ON_ERROR_STOP=1', '-d', database];
const sql = text => run('psql', psqlArgs, text);
const one = text => JSON.parse(sql(`SELECT row_to_json(q) FROM (${text}) q LIMIT 1;`) || 'null');
const literal = value => `'${String(value).replaceAll("'", "''")}'`;

const token = 'ts_synthetic_token_with_enough_length';
const $env = {SIGNATUREGATE_TYMESLOT_WEBHOOKS: JSON.stringify({41: 'ts_another_host', 42: token})};
const evaluate = (value, $json, env) => typeof value === 'string' && value.startsWith('=')
  ? vm.runInNewContext('(' + value.slice(1).trim().replace(/^\{\{|\}\}$/g, '') + ')', {$json, $env: env, JSON}) : value;

// Follow the connections the way n8n would, for one request. Returns the HTTP answer.
async function deliver(raw, headers, {env = $env, role = 'synthetic_n8n'} = {}) {
  let name = 'Webhook - Tymeslot Event';
  let json = {headers};
  for (let step = 0; step < 12; step++) {
    const node = nodes[name];
    const p = node.parameters;
    let output = 0;
    if (node.type.endsWith('.code')) {
      const context = {$env: env, Buffer, $input: {first: () => ({json})}, helpers: {getBinaryDataBuffer: async () => Buffer.from(raw)}};
      [{json}] = JSON.parse(JSON.stringify(await vm.runInNewContext(`(async function(){${p.jsCode}})`, context).call(context)));
    } else if (node.type.endsWith('.if')) {
      const value = evaluate(p.conditions.conditions[0].leftValue, json, env);
      assert.equal(typeof value, 'boolean', name + ' needs a strict boolean');
      output = value ? 0 : 1;
    } else if (node.type.endsWith('.crypto')) {
      assert.deepEqual([p.action, p.type, p.encoding], ['hmac', 'SHA256', 'hex']);
      json = {...json, [p.dataPropertyName]: createHmac('sha256', evaluate(p.secret, json, env)).update(evaluate(p.value, json, env)).digest('hex')};
    } else if (node.type.endsWith('.postgres')) {
      const [value] = vm.runInNewContext(p.options.queryReplacement.slice(1).trim().replace(/^\{\{|\}\}$/g, ''), {$json: json, JSON});
      const query = p.query.replace('$1', () => literal(value));
      const result = await new Promise(resolve => {
        const child = spawn('psql', psqlArgs);
        let out = ''; let error = '';
        child.stdout.on('data', data => { out += data; });
        child.stderr.on('data', data => { error += data; });
        child.on('close', code => resolve({code, out, error}));
        child.stdin.end(`SET ROLE ${role};\n${query}`);
      });
      if (result.code !== 0) return {status: 500, error: result.error, retried: true};  // n8n answers 500; Tymeslot retries.
      json = {receipt: JSON.parse(result.out)};
    } else if (node.type.endsWith('.respondToWebhook')) {
      return {status: evaluate(p.options.responseCode, json, env), ...JSON.parse(JSON.stringify(evaluate(p.responseBody, json, env)))};
    }
    name = workflow.connections[name].main[output][0].node;
  }
  throw new Error('workflow did not answer');
}

let delivery = 1000;
const sign = (raw, {key = token, at = Math.floor(Date.now() / 1000), id = String(++delivery)} = {}) => ({
  'x-tymeslot-token': key, 'x-tymeslot-delivery-id': id,
  'x-tymeslot-signature': `t=${at},v1=${createHmac('sha256', key).update(`${at}.${raw}`).digest('hex')}`,
});
const iso = minutes => new Date(Date.now() + minutes * 60000).toISOString();
const secretText = 'SYNTHETIC PRIVATE ANSWER';
function payload(event, meeting = {}, extra = {}) {
  return JSON.stringify({event, timestamp: iso(0), webhook_id: '42', data: {series: null, meeting: {
    id: 'aaaaaaaa-0000-4000-8000-000000000001', uid: 'synthetic-uid', title: secretText, summary: secretText, description: secretText,
    start_time: iso(2880), end_time: iso(2940), duration: 60, status: 'confirmed', meeting_type: 'Synthetic session',
    location: secretText, location_kind: 'video', managed_by_host: false,
    organizer: {name: 'Synthetic Host', email: 'host50@example.invalid', title: null, user_id: 7, note: secretText},
    attendee: {name: "Synthetic O'Guest", email: 'Guest50@example.invalid', phone: '+1 555 0100', company: null, timezone: 'Etc/UTC',
      message: secretText, custom_field_answers: [{id: 'q', label: 'Health', type: 'text', value: secretText, display: secretText}]},
    guests: [{email: 'plus50@example.invalid', name: secretText, status: 'pending', responded_at: null}],
    urls: {view: 'https://schedule.example.invalid/v', reschedule: 'https://schedule.example.invalid/r', cancel: 'https://schedule.example.invalid/c', meeting: 'https://meet.example.invalid/x'},
    booking_page: null, video: {enabled: true, attendee_url: 'https://meet.example.invalid/x'}, created_at: iso(-60), updated_at: iso(-60), ...meeting,
  }, ...extra}});
}
const send = (raw, options) => deliver(raw, sign(raw, options));

run('createdb', [database]);
try {
  sql(read('db/schema.sql'));
  // Least privilege: the ingest login gets the three tables, person roles to read, and audit rows to add.
  sql(`CREATE ROLE synthetic_n8n; GRANT USAGE ON SCHEMA public TO synthetic_n8n;
    GRANT SELECT, INSERT, UPDATE, DELETE ON public.appointments TO synthetic_n8n;
    GRANT SELECT, INSERT ON public.appointment_provider_events TO synthetic_n8n;
    GRANT SELECT ON public.appointment_provider_hosts, public.person_roles TO synthetic_n8n;
    GRANT INSERT ON public.audit_log TO synthetic_n8n;`);

  // Requests that must not be recorded, and the answer that decides whether Tymeslot tries again.
  const created = payload('meeting.created');
  assert.equal((await deliver(created, sign(created), {env: {}})).status, 503, 'unconfigured');
  assert.equal((await send(created, {key: 'ts_unknown'})).status, 503, 'unknown token is retried');
  assert.equal((await deliver(created.replace('Synthetic session', 'Changed session'), sign(created))).status, 401, 'altered body');
  assert.equal((await deliver(created, {...sign(created), 'x-tymeslot-signature': undefined})).status, 401, 'unsigned');
  assert.equal((await send(created, {at: Math.floor(Date.now() / 1000) - 600})).status, 425, 'replayed');
  assert.equal((await send(created, {key: 'ts_another_host'})).status, 422, "another host's token");
  assert.equal((await send('not json')).status, 422);
  assert.equal((await send(payload('meeting.created', {end_time: iso(0)}))).status, 422, 'ends before it starts');
  assert.equal((await send(payload('meeting.created', {organizer: {}}))).status, 422);
  assert.equal((await send(created, {id: ''})).status, 422);
  const test = JSON.stringify({event: 'webhook.test', timestamp: iso(0), webhook_id: 'test', data: {test: true}});
  assert.deepEqual(await send(test), {status: 200, ok: true}, 'the connection test succeeds');
  assert.equal((await send(payload('meeting.future_event'))).status, 200, 'unknown events do not disable the webhook');
  assert.equal(sql('SELECT count(*) FROM public.appointments;'), '0');

  // A guest without any account books. Five copies of one delivery arrive at once.
  const headers = sign(created);
  const copies = await Promise.all(Array.from({length: 5}, () => deliver(created, headers)));
  assert.deepEqual(copies.map(copy => copy.outcome).sort(), ['applied', 'duplicate', 'duplicate', 'duplicate', 'duplicate']);
  let row = one('SELECT * FROM public.appointments');
  assert.equal(row.provider_booking_id, 'meeting:aaaaaaaa-0000-4000-8000-000000000001');
  assert.equal(row.booking_email, 'guest50@example.invalid');
  assert.equal(row.booking_name, "Synthetic O'Guest");
  assert.equal(row.participant_person_id, null);
  assert.equal(row.cancel_url, 'https://schedule.example.invalid/c');

  // Move, then cancel. A retry of the first event afterwards changes nothing.
  assert.equal((await send(payload('meeting.rescheduled', {start_time: iso(4320), end_time: iso(4380)}))).outcome, 'applied');
  assert.equal((await send(payload('meeting.cancelled', {status: 'cancelled', start_time: iso(4320), end_time: iso(4380),
    cancellation: {cancelled_at: iso(-1), reason: secretText}}))).outcome, 'applied');
  await send(payload('meeting.created', {start_time: iso(4320), end_time: iso(4380)}));
  assert.equal(one('SELECT status FROM public.appointments').status, 'cancelled');

  // Approval outcomes.
  const approval = {requested_at: iso(-30), deadline_at: iso(30), resolved_at: null};
  await send(payload('meeting.requested', {id: 'b1', status: 'awaiting_approval', approval}));
  await send(payload('meeting.declined', {id: 'b1', status: 'cancelled', approval, decline: {declined_at: iso(-2), reason: secretText}}));
  await send(payload('meeting.request_expired', {id: 'b2', status: 'expired', approval}));
  assert.equal(one("SELECT status FROM public.appointments WHERE provider_booking_id='meeting:b1'").status, 'declined');
  assert.equal(one("SELECT status FROM public.appointments WHERE provider_booking_id='meeting:b2'").status, 'expired');

  // A series records each session; cancelling the rest closes them.
  const sessions = [1, 2, 3].map(n => ({position: n, meeting_id: 's' + n, meeting_uid: 'u' + n, start: iso(n * 10000), end: iso(n * 10000 + 60), status: 'confirmed', join_url: 'https://meet.example.invalid/x'}));
  await send(payload('meeting.series_created', {id: 's1', start_time: sessions[0].start, end_time: sessions[0].end}, {series: {id: 'x', count: 3, sessions}}));
  await send(payload('meeting.series_cancelled', {id: 's2', status: 'cancelled', start_time: sessions[1].start, end_time: sessions[1].end,
    cancellation: {cancelled_at: iso(0), reason: null}}, {series: {id: 'x', count: 3, sessions: sessions.slice(1)}}));
  assert.equal(sql("SELECT string_agg(status, ',' ORDER BY provider_booking_id) FROM public.appointments WHERE provider_booking_id LIKE 'meeting:s%';"), 'scheduled,cancelled,cancelled');

  // Two seats of one group meeting are separate appointments; a moved seat stays the same one.
  const seat = (id, previous = null) => ({id: 'group', seat: {id, capacity: 8, seats_taken: 2, previous}});
  await send(payload('meeting.created', seat('p1')));
  await send(payload('meeting.created', seat('p2')));
  await send(payload('meeting.rescheduled', {...seat('p3', {seat_id: 'p1', meeting_id: 'group', start_time: iso(2880)}), id: 'group2'}));
  assert.equal(sql("SELECT string_agg(provider_booking_id, ',' ORDER BY provider_booking_id) FROM public.appointments WHERE provider_booking_id LIKE 'seat:%';"), 'seat:p2,seat:p3');

  // A script or plain-HTTP link is dropped. A database outage is retried, not acknowledged.
  await send(payload('meeting.created', {id: 'unsafe', urls: {cancel: 'javascript:alert(1)', reschedule: 'http://schedule.example.invalid/r'}}));
  row = one("SELECT cancel_url, reschedule_url FROM public.appointments WHERE provider_booking_id='meeting:unsafe'");
  assert.deepEqual(row, {cancel_url: null, reschedule_url: null});
  sql('REVOKE INSERT ON public.appointments FROM synthetic_n8n;');
  const failed = payload('meeting.created', {id: 'outage'});
  assert.equal((await send(failed, {id: '9000'})).status, 500);
  assert.equal(sql("SELECT count(*) FROM public.appointment_provider_events WHERE delivery_id='9000';"), '0', 'a failed event must leave no receipt');
  sql('GRANT INSERT ON public.appointments TO synthetic_n8n;');
  assert.equal((await send(failed, {id: '9000'})).outcome, 'applied');

  // Nothing private from the payload is stored anywhere.
  const stored = run('pg_dump', ['--data-only', '-t', 'public.appointment*', '-t', 'public.audit_log', '-d', database]);
  for (const text of [secretText, '555 0100', 'plus50', 'meet.example.invalid', 'synthetic-uid', token]) assert.ok(!stored.includes(text), text);
  const audit = run('pg_dump', ['--data-only', '-t', 'public.audit_log', '-d', database]);
  assert.ok(audit.includes('appointment.cancelled') && !audit.includes('schedule.example.invalid') && !audit.includes('guest50'));
  console.log('PASS appointment events: signature, replay, retry classes, concurrency, lifecycle, series, seats, minimization and least privilege');
} finally {
  run('dropdb', ['--if-exists', database]);
  spawnSync('psql', ['-X', '-q', '-d', 'postgres', '-c', 'DROP ROLE IF EXISTS synthetic_n8n;']);
}
