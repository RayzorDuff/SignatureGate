import fs from 'node:fs/promises';
import path from 'node:path';
import {chromium,expect,request} from '@playwright/test';
import {isolate,query} from '../helpers.mjs';
import {check,connection} from '../database.mjs';
import {browserTarget} from '../safety.mjs';

process.umask(0o077);
const target=browserTarget();
if(!process.env.E2E_SETUP_DIRECTORY)throw Error('Private setup directory required');
const base=path.resolve(process.env.E2E_SETUP_DIRECTORY);
const read=async name=>JSON.parse(await fs.readFile(path.join(base,name),'utf8'));
const app=await read('application.json'),credentials=await read('practitioner-credentials.json');
if(app.name!=='SignatureGate E2E'||app.isPublic!==false||app.slug!=='signaturegate-e2e'||
   credentials.username!=='practitioner@example.com'||credentials.created!==true)
  throw Error('Expected provisioned private synthetic practitioner');
if((await read('practitioner-setup-result.json')).passed!==true)throw Error('Practitioner setup receipt required');
await check();
const out=path.join(base,'practitioner-matrix-'+Date.now());await fs.mkdir(out,{mode:0o700});
const actor=credentials.username,practitioner='27000000-0000-4000-8000-000000000002';
const members=['27000000-0000-4000-8000-000000000003','27000000-0000-4000-8000-000000000004'];
const contributors=['27400000-0000-4000-8000-000000000003','27400000-0000-4000-8000-000000000004'];
const donations=['27400000-0000-4000-8000-000000000013','27400000-0000-4000-8000-000000000014'];
const notes=['Synthetic practitioner assigned history fixture','Synthetic practitioner unrelated history fixture'];
const result={scope:'Synthetic practitioner; actual private app, no review/cash submission or reset',checks:{}};
const snapshot=()=>query("SELECT (SELECT md5(coalesce(string_agg(row_to_json(d)::text,',' ORDER BY donation_id),'')) FROM donations d) donation_digest,(SELECT count(*)::int FROM audit_log) audits,(SELECT count(*)::int FROM donations WHERE notes='SignatureGate E2E cash operation' AND amount_cents=137) original_cash");
let browser,context;
try {
  const api=await request.newContext({baseURL:target.origin,storageState:path.join(base,'admin-api-state.json'),
    extraHTTPHeaders:{Origin:target.origin,'X-Requested-By':'Appsmith','X-Appsmith-EnvironmentId':'unused_env'}});
  try {
    const response=await api.get('/api/v1/applications/home',{params:{workspaceId:app.workspaceId}});
    const listing=await response.json();
    if(response.status()!==200||listing.data.filter(a=>a.id===app.id&&a.isPublic===false).length!==1)throw Error('Private app mismatch');
    const responseDS=await api.get('/api/v1/datasources',{params:{workspaceId:app.workspaceId}});
    const sources=(await responseDS.json()).data.filter(s=>s.name==='signaturegate-postgres'&&s.workspaceId===app.workspaceId);
    const config=sources[0]?.datasourceStorages?.unused_env?.datasourceConfiguration;
    if(responseDS.status()!==200||sources.length!==1||config?.endpoints?.length!==1||
       config.endpoints[0].host!=='postgres-e2e'||Number(config.endpoints[0].port)!==5432||
       config.authentication?.databaseName!=='signaturegate_e2e')throw Error('Dedicated datasource mismatch');
    result.checks.privateAppAndDatasource=true;
  } finally {await api.dispose();}
  const access=(await query('SELECT is_practitioner,is_document_reviewer,is_donations_reviewer FROM application_access($1)',[actor]))[0];
  if(!access?.is_practitioner||access.is_document_reviewer||access.is_donations_reviewer)throw Error('Practitioner role fixture differs');
  const scope=(await query('SELECT application_member_access($1,$2::uuid,false) assigned,application_member_access($1,$3::uuid,false) unrelated',[actor,...members]))[0];
  if(scope.assigned!==true||scope.unrelated!==false)throw Error('Member scope differs');
  result.checks.backendMemberScope=true;
  const allowed=await query('SELECT storage_location_name FROM issue19_release_storage_locations($1,$2::uuid,$3::uuid)',[actor,members[0],practitioner]);
  const forbidden=await query('SELECT storage_location_name FROM issue19_release_storage_locations($1,$2::uuid,$3::uuid)',[actor,members[1],practitioner]);
  if(allowed.length!==1||allowed[0].storage_location_name!=='Synthetic assigned location'||forbidden.length!==0)throw Error('Location scope differs');
  result.checks.backendLocationScope=true;
  const {db}=await connection();
  try {
    await db.query('BEGIN');await db.query('SELECT pg_advisory_xact_lock(274027)');
    for(let i=0;i<2;i++) {
      await db.query("INSERT INTO contributors(contributor_id,person_id,contributor_type,status,source) VALUES($1,$2,'individual','active','test3_practitioner_matrix') ON CONFLICT(contributor_id) DO NOTHING",[contributors[i],members[i]]);
      const contributor=(await db.query('SELECT person_id,source,status FROM contributors WHERE contributor_id=$1',[contributors[i]])).rows[0];
      if(contributor.person_id!==members[i]||contributor.source!=='test3_practitioner_matrix'||contributor.status!=='active')throw Error('Reserved contributor fixture differs');
      const linkId='27400000-0000-4000-8000-00000000002'+(i+3);
      await db.query("INSERT INTO contributor_member_links(contributor_member_link_id,contributor_id,member_id,status,link_reason) VALUES($1,$2,$3,'active','Synthetic practitioner history fixture') ON CONFLICT(contributor_member_link_id) DO NOTHING",[linkId,contributors[i],members[i]]);
      const links=(await db.query("SELECT member_id,link_reason FROM contributor_member_links WHERE contributor_id=$1 AND status='active'",[contributors[i]])).rows;
      if(links.length!==1||links[0].member_id!==members[i]||links[0].link_reason!=='Synthetic practitioner history fixture')throw Error('Reserved contributor/member link differs');
      await db.query("INSERT INTO donations(donation_id,contributor_id,member_id,donor_kind,provider,provider_reference,amount_cents,currency,donated_at,notes,status) VALUES($1,$2,$3,'identified','synthetic_e2e',$4,$5,'USD',now(),$6,'pending_review') ON CONFLICT(donation_id) DO NOTHING",[donations[i],contributors[i],members[i],'test3-practitioner-'+i,i===0?151:999,notes[i]]);
      const donation=(await db.query('SELECT contributor_id,member_id,provider,amount_cents,notes,status FROM donations WHERE donation_id=$1',[donations[i]])).rows[0];
      if(donation.contributor_id!==contributors[i]||donation.member_id!==members[i]||donation.provider!=='synthetic_e2e'||donation.amount_cents!==(i===0?151:999)||donation.notes!==notes[i]||donation.status!=='pending_review')throw Error('Reserved donation fixture differs');
    }
    await db.query('COMMIT');result.checks.syntheticHistoryFixtures=true;
  } catch(error) {await db.query('ROLLBACK');throw error;} finally {await db.end();}
  const before=await snapshot();if(before[0].original_cash!==1)throw Error('Original accepted cash fixture missing');
  const cases=[
    ["SELECT application_review_donation($1,$2::uuid,'verified','Synthetic denied review')",[actor,donations[0]],'Permission denied: contributions.review'],
    ["SELECT application_record_cash($1,'__anonymous__',true,151,now(),'Synthetic denied anonymous')",[actor],'Anonymous cash requires reviewer permission and explicit anonymous selection'],
    ["SELECT application_record_cash($1,$2,false,151,now(),'Synthetic denied unrelated')",[actor,'contributor:'+contributors[1]],'Contributor outside permitted cash-entry scope'],
    ["SELECT issue19_set_practitioner_storage_location($1,$2::uuid,'Synthetic forbidden location',true,'Synthetic fixture','Synthetic denied mutation')",[actor,practitioner],'Document reviewer permission required'],
  ];
  const deniedConnection=await connection();
  try {
    for(const [sql,parameters,expected] of cases) {
      await deniedConnection.db.query('BEGIN');let denied=false;
      try {await deniedConnection.db.query(sql,parameters);} catch(error) {denied=error.message===expected;}
      finally {await deniedConnection.db.query('ROLLBACK');}
      if(!denied)throw Error('Canonical forbidden mutation denial differs');
    }
    result.checks.fourBackendMutationDenials=true;
  } finally {await deniedConnection.db.end();}
  browser=await chromium.launch();context=await browser.newContext();await isolate(context);
  const page=await context.newPage();await page.goto(target.origin+'/user/login');
  await page.getByPlaceholder('Enter your email',{exact:true}).fill(actor);
  await page.getByPlaceholder('Enter your password',{exact:true}).fill(credentials.password);
  await page.getByRole('button',{name:'Sign in',exact:true}).click();
  await expect(page.getByPlaceholder('Enter your password',{exact:true})).toBeHidden({timeout:30000});
  result.checks.freshPractitionerLogin=true;
  await context.tracing.start({screenshots:true,snapshots:true});
  await page.goto(target.origin+target.app);
  const selector=page.locator('[data-widgetname-cy="selDonationMember"]');
  await selector.getByText('Select Contributor, Participant, or Anonymous cash donor',{exact:true}).click();
  const label='Synthetic assigned participant (Contributor and Participant)';
  await expect(page.getByText(label,{exact:true})).toBeVisible({timeout:30000});
  await expect(page.getByText('Synthetic unrelated participant (Contributor and Participant)',{exact:true})).toHaveCount(0);
  await expect(page.getByText('Anonymous cash donor',{exact:true})).toHaveCount(0);
  await page.getByText(label,{exact:true}).click();result.checks.scopedDonorSelector=true;
  const table=page.locator('[data-widgetname-cy="DonationsTable"]');
  await expect(table.getByText(notes[0],{exact:true})).toBeVisible({timeout:30000});
  await expect(page.getByText(notes[1],{exact:true})).toHaveCount(0);result.checks.assignedHistoryVisible=true;
  let readOnly=true;
  for(const name of ['Verify','Reject','Reassign']) {
    const controls=table.getByRole('button',{name,exact:true});
    for(const control of await controls.all())if(await control.isVisible()&&await control.isEnabled())readOnly=false;
  }
  result.checks.historyReviewControlsReadOnly=readOnly;
  await page.goto(target.origin+target.app+'?contributor_id='+contributors[1]);
  await expect(selector.getByText('Select Contributor, Participant, or Anonymous cash donor',{exact:true})).toBeVisible({timeout:30000});
  await expect(page.getByText(notes[1],{exact:true})).toHaveCount(0);
  await expect(page.locator('[data-widgetname-cy="navMenuPeople"]')).toBeVisible();
  result.checks.unrelatedDirectLinkDeniedWithNavigation=true;
  if(JSON.stringify(before)!==JSON.stringify(await snapshot()))throw Error('Donations/audit changed during protected probes');
  result.checks.donationsAuditAndOriginalCashPreserved=true;
  if(!readOnly)throw Error('Practitioner history exposes enabled review/reassignment controls');
  result.passed=true;
} catch(error) {
  result.passed=false;result.errorClass=error.constructor.name;
  await fs.writeFile(path.join(out,'private-error.txt'),String(error));
  if(context) {
    const page=context.pages()[0];
    if(page)await fs.writeFile(path.join(out,'private-body.txt'),await page.locator('body').innerText());
  }
} finally {
  if(context){await context.tracing.stop({path:path.join(out,'private-trace.zip')}).catch(()=>{});await context.close();}
  if(browser)await browser.close();
  await fs.writeFile(path.join(out,'result.json'),JSON.stringify(result,null,2));
  console.log(JSON.stringify({evidence:out,...result}));
}
if(!result.passed)process.exitCode=1;
