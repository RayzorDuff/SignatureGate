// Verify the signature, then keep only what appointment history needs. Questions, answers, messages,
// phone numbers, titles, notes, reasons, guests and join links are dropped here and never stored.
const { webhook_key, delivery_id, signature, body, computed_signature } = $input.first().json;
const answer = (status, error) => [{ json: { ingest: false, status, error } }];
let difference = String(computed_signature || '').length === 64 ? 0 : 1;
for (let i = 0; i < 64; i++) difference |= signature.charCodeAt(i) ^ String(computed_signature || '').charCodeAt(i);
if (difference !== 0) return answer(401, 'Signature does not match');

let event;
try { event = JSON.parse(body); } catch (error) { return answer(422, 'Event is not JSON'); }
if (event?.event === 'webhook.test') return answer(200, null);
if (String(event?.webhook_id) !== webhook_key) return answer(422, 'Webhook identifier does not match its token');
const types = {
  'meeting.created': 'scheduled', 'meeting.series_created': 'scheduled',
  'meeting.requested': 'requested', 'meeting.series_requested': 'requested',
  'meeting.rescheduled': 'rescheduled',
  'meeting.cancelled': 'cancelled', 'meeting.series_cancelled': 'cancelled',
  'meeting.declined': 'declined', 'meeting.series_declined': 'declined',
  'meeting.request_expired': 'expired', 'meeting.series_request_expired': 'expired',
};
if (!Object.hasOwn(types, event.event)) return answer(200, null);
const type = types[event.event];

const meeting = event.data?.meeting;
const time = value => (typeof value === 'string' && !Number.isNaN(Date.parse(value)) ? value : null);
const text = value => (typeof value === 'string' && value.trim() ? value.trim() : null);
const link = value => (typeof value === 'string' && /^https:\/\/[^\s"'<>]+$/.test(value) ? value : null);
const bookingId = (seat, id) => (seat ? 'seat:' + seat : id ? 'meeting:' + id : null);
const timed = (from, to) => time(from) && time(to) && Date.parse(to) > Date.parse(from);
const host = meeting?.organizer?.user_id;
const id = bookingId(meeting?.seat?.id, meeting?.id);
if (!delivery_id || host === null || host === undefined || !id || !time(event.timestamp) || !timed(meeting.start_time, meeting.end_time)) {
  return answer(422, 'Event is missing required appointment fields');
}

const shared = { type: text(meeting.meeting_type), name: text(meeting.attendee?.name), email: text(meeting.attendee?.email) };
const bookings = [{
  booking_id: id,
  replaces_booking_id: type === 'rescheduled' ? bookingId(meeting.seat?.previous?.seat_id, null) : null,
  details_current: true, starts_at: meeting.start_time, ends_at: meeting.end_time, ...shared,
  cancel_url: link(meeting.urls?.cancel), reschedule_url: link(meeting.urls?.reschedule),
}];
// A series announces all its sessions once. Their times are as announced, so they never replace newer ones.
for (const session of event.event.startsWith('meeting.series_') ? event.data.series?.sessions || [] : []) {
  const sessionId = bookingId(session.seat_id, session.meeting_id);
  if (sessionId === id) continue;
  if (!sessionId || !timed(session.start, session.end)) return answer(422, 'Series session is incomplete');
  bookings.push({ booking_id: sessionId, details_current: false, starts_at: session.start, ends_at: session.end, ...shared });
}

const settled = time(meeting.approval?.resolved_at) || time(meeting.created_at);
const statusAt = {
  scheduled: settled, rescheduled: settled, requested: time(meeting.approval?.requested_at),
  cancelled: time(meeting.cancellation?.cancelled_at), declined: time(meeting.decline?.declined_at),
  expired: time(meeting.approval?.resolved_at),
}[type];
return [{ json: { ingest: true, event: {
  delivery_id, event_type: type, sent_at: event.timestamp, status_at: statusAt, host_id: String(host), bookings,
} } }];
