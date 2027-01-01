# Appointment history contract

SignatureGate shows a person their appointments and lets assigned staff see them. The scheduling service keeps running the bookings. Tymeslot is the first provider; the tables and functions name no provider.

## Who owns what

| Fact | Owner |
| --- | --- |
| Availability, bookings, moves, cancellations, calendar and meeting links, confirmation and reminder email | Scheduling service |
| Which person a booking belongs to, which practitioner hosts it, who may see it, attendance | SignatureGate |
| Questions, answers, messages and notes entered while booking | Scheduling service only; never copied |
| Payments, donations, agreements and intake | Their existing owners; an appointment changes none of them |

Guests book without an account. Seeing history needs only an active SignatureGate sign-in (`person_app_accounts`), never a scheduling or Google Workspace account. Calendar and meeting credentials stay with the scheduling service.

## Verified Tymeslot interface

Checked in the v1.48.1 source, the version RootedOps pins. Recheck `Tymeslot.Webhooks`, `PayloadBuilder` and `WebhookWorker` before changing that version.

- Each organizer creates their own webhook, with its own token. There is no booking API, so a missed event cannot be fetched later.
- `X-Tymeslot-Signature` is `t=<unix>,v1=<hex>`: HMAC-SHA256 of `<unix>.<raw body>`, keyed with the token. Every retry is signed again.
- `X-Tymeslot-Delivery-Id` is the same on every retry of one delivery.
- A 5xx, 408, 425 or 429 answer is retried for about 11 hours. Any other 4xx is dropped. Ten failed deliveries in a row switch the webhook off.
- On a retry the status is as it was at the event, while times are read again. The envelope time is when the request was built, not when the event happened.
- Cancelled and expired bookings never reopen. A confirmed booking can return to "awaiting approval" when moved.
- Each seat of a group meeting is its own booking, and moving it gives it a new identifier. A series is announced once with all its sessions.
- There is no attendance or no-show event, and no sign that the guest's email was verified.
- The booking `uid` and the cancel and reschedule links act for whoever holds them.

## Recording events

Tymeslot → n8n workflow `SignatureGate - Tymeslot - Appointment Events` → `application_ingest_appointment_event`. The workflow checks the signature and five-minute window, removes everything not listed below, and acknowledges only after the database commits. It saves no execution data, because payloads hold personal details and working links.

- Stored: provider identifiers, host account, type, times, status, the two guest links, and the booking name and email until a person is linked.
- One receipt per delivery makes repeats harmless. Reusing an identifier for another event is refused.
- Times follow the newest delivery. Status follows the time the provider gives for it. An ending always wins and is final.
- A moved seat stays the same appointment and keeps its person, whichever event arrives first.
- Series sessions after the first have no guest links until an event about that session arrives.

## Identity

An equal email never links a booking. It only lists candidates for a Document Reviewer, who links, corrects or removes the person with a reason. Linking clears the booking name and email. A Directory Manager maps each scheduling host account to one practitioner; ending a mapping leaves earlier appointments as they were.

## Access

| Caller | Sees |
| --- | --- |
| Linked person | Own appointments; guest links only while the booking is open |
| Practitioner | Appointments they host, for people currently assigned to them; no guest links |
| Document Reviewer | All linked appointments and the review queue; no guest links |
| Directory Manager | Host mappings and integration status, not appointments |
| Donations Reviewer | Nothing |

These use the existing accounts, roles and assignments. `application_access` is unchanged. Like the other guarded functions, they trust the signed-in email passed by Appsmith and run with the caller's table rights; the three tables grant nothing to PUBLIC.

## Threats considered

| Threat | Handling |
| --- | --- |
| Forged, altered or replayed event | Signature over the raw bytes, time window, delivery receipt |
| One organizer's token used for another's webhook | Token and webhook identifier must match |
| Booking with someone else's email | No automatic link; the person sees nothing until a reviewer links it |
| Guest links leaking | Returned only to the linked person; absent from audit, receipts, responses and execution history |
| Health details reaching SignatureGate | Dropped in the workflow, before the database |
| Revoked account, role or assignment | Checked on every read |

## Open decisions

- How long to keep appointments and the contact details of bookings nobody links.
- Whether practitioners should see bookings by people not yet assigned to them. Today they use the scheduling service for those.
- Whether participants may sign in to the operator application, or need a separate page.
