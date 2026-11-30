const identities=new Map([
  ['SignatureGate E2E','signaturegate-e2e'],
  ['SignatureGate PR52 Named E2E','signaturegate-pr52-named-e2e'],
  ['SignatureGate PR52 Scoped E2E','signaturegate-pr52-scoped-e2e'],
]);

export function privateApp(app,target) {
  if(!identities.has(app.name)||app.isPublic!==false||
     app.slug!==identities.get(app.name)||!/^[a-f0-9]{24}$/.test(app.id||'')||
     !/^[a-f0-9]{24}$/.test(app.workspaceId||'')||
     !target.app.startsWith('/app/'+app.slug+'/'))
    throw Error('Wrong private synthetic app identity/path');
}
