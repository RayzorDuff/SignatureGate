// Appsmith CE sends executeActionDTO as a multipart part, not a JSON request.
export function executedActionId(body) {
  return typeof body==='string' ? body.match(/"actionId"[ \t\r\n]*:[ \t\r\n]*"([a-f0-9]{24})"/)?.[1] : undefined;
}
