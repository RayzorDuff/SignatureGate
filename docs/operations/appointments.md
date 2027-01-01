# Appointments

Scheduling stays in Tymeslot. SignatureGate keeps a history for the people and practitioners involved; see the [contract](../engineering/specifications/appointments.md). Nothing here is active until an operator completes the setup.

## Set up

1. Apply the `appointment_history` migration through the [normal upgrade](../UPGRADING.md).
2. Grant the n8n database login: read, insert, update and delete on `appointments`; read and insert on `appointment_provider_events`; read on `appointment_provider_hosts` and `person_roles`; insert on `audit_log`. Give the Appsmith login read, insert and update on the first and third tables and read on the second.
3. Import `SignatureGate - Tymeslot - Appointment Events` **inactive** and select the SignatureGate database credential.
4. In Tymeslot, each organizer adds a webhook to `/webhook/signaturegate/tymeslot/events` and selects the meeting events.
5. Put each webhook's number and token in the private n8n variable `SIGNATUREGATE_TYMESLOT_WEBHOOKS`, as `{"41":"token"}`. Restart n8n, activate the workflow and use Tymeslot's **Test** button.
6. A Directory Manager maps each host account to its practitioner with `application_set_appointment_host`. `application_appointment_hosts` lists accounts seen but not mapped.

Use a fictional booking first. Do not put real bookings through a test installation.

## Link bookings to people

`application_appointment_review_queue` lists bookings without a person or practitioner. Confirm identity another way before linking: an equal email can belong to someone else, and some people share one. Use `application_link_appointment_participant` with a reason. The same call corrects a wrong link, or removes it when no person is given.

## When something looks wrong

| Sign | Meaning and next step |
| --- | --- |
| `application_appointment_integration_status` shows no recent event | Check the webhook is on in Tymeslot; ten failures in a row switch it off |
| 503 in Tymeslot's delivery log | Variable missing, or token not in it. Correct it within about 11 hours and the retries succeed |
| 401 | Signature wrong; something changed the request on the way |
| 425 | Clocks differ by more than five minutes |
| 422 | Event lacks a required field, usually after a Tymeslot upgrade; recheck the contract |
| 500 | Database refused it; check grants. It is retried |
| Booking in Tymeslot but not here after 11 hours | Cannot be fetched again. A later move or cancellation records it |

After regenerating a token, update the variable straight away.

## Stop or roll back

Turn the webhook off in Tymeslot, then deactivate the workflow. Booking continues and history stays as it was. Events during the pause are not sent later. The migration only adds objects, so older application versions keep working; do not drop the tables, which hold reviewed links and attendance.
