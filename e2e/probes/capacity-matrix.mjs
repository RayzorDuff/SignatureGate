// Additional native acceptance; preserves the existing cash fixture and grants.
import fs from 'node:fs/promises';
import path from 'node:path';
import {chromium,expect,request} from '@playwright/test';
import {isolate,query} from '../helpers.mjs';
import {connection,check} from '../database.mjs';
import {browserTarget} from '../safety.mjs';

process.umask(0o077);
const target=browserTarget();
const base=path.resolve(process.env.E2E_SETUP_DIRECTORY || '');
if(!process.env.E2E_SETUP_DIRECTORY)throw Error('Private setup directory required');
const app=JSON.parse(await fs.readFile(path.join(base,'application.json'),'utf8'));
if(app.name!=='SignatureGate E2E'||app.isPublic!==false||app.slug!=='signaturegate-e2e')
  throw Error('Wrong private synthetic app');
await check();
const out=path.join(base,'capacity-matrix-'+Date.now());await fs.mkdir(out,{mode:0o700});
const result={scope:'Synthetic capacity fixtures, actual reviewer UI, no cash submit or reset',checks:{}};
const ids=['27300000-0000-4000-8000-000000000005','27300000-0000-4000-8000-000000000006','27300000-0000-4000-8000-000000000007'];
const names=[['Synthetic CapacityContributor','Only'],['Synthetic CapacityParticipant','Only'],['Synthetic CapacityDual','Person']];
const labels=['Synthetic CapacityContributor Only (Individual Contributor)','Synthetic CapacityParticipant Only (Participant; creates Contributor capacity)','Synthetic CapacityDual Person (Contributor and Participant)'];
let browser,context;
try {
  const api=await request.newContext({baseURL:target.origin,storageState:path.join(base,'admin-api-state.json'),
    extraHTTPHeaders:{Origin:target.origin,'X-Requested-By':'Appsmith','X-Appsmith-EnvironmentId':'unused_env'}});
  try {
    const r=await api.get('/api/v1/applications/home',{params:{workspaceId:app.workspaceId}});
    const d=await r.json();
    if(r.status()!==200||d.data.filter(a=>a.id===app.id&&a.name===app.name&&a.isPublic===false).length!==1)
      throw Error('Live private app mismatch');
    const response=await api.get('/api/v1/datasources',{params:{workspaceId:app.workspaceId}});
    const sources=(await response.json()).data.filter(s=>s.name==='signaturegate-postgres'&&s.workspaceId===app.workspaceId);
    if(response.status()!==200||sources.length!==1)throw Error('Dedicated datasource missing');
    const config=sources[0].datasourceStorages?.unused_env?.datasourceConfiguration;
    if(config?.endpoints?.length!==1||config.endpoints[0].host!=='postgres-e2e'||Number(config.endpoints[0].port)!==5432||config.authentication?.databaseName!=='signaturegate_e2e'||config.authentication?.username!=='signaturegate_e2e')
      throw Error('Datasource left dedicated synthetic database');
    result.checks.privateAppAndDatasource=true;
  } finally {await api.dispose();}
  const counts=()=>query('SELECT (SELECT count(*)::int FROM donations) donations,(SELECT count(*)::int FROM audit_log) audits');
  const before=await counts();
  const {db}=await connection();
  try {
    await db.query('BEGIN');await db.query('SELECT pg_advisory_xact_lock(273030)');
    const existing=(await db.query('SELECT person_id,first_name,last_name,notes FROM people WHERE person_id=ANY($1::uuid[])',[ids])).rows;
    if(existing.length!==0&&existing.length!==3)throw Error('Partial reserved synthetic fixture');
    if(existing.length===0) {
      for(let i=0;i<ids.length;i++)await db.query('INSERT INTO people(person_id,display_name,first_name,last_name,notes) VALUES($1,$2,$3,$4,$5)',[ids[i],names[i].join(' '),...names[i],'Test3 capacity matrix synthetic fixture']);
      for(const i of [1,2])await db.query('INSERT INTO members(member_id,person_id,status) VALUES($1,$1,$2)',[ids[i],'active']);
      for(const i of [0,2])await db.query('INSERT INTO contributors(contributor_id,person_id,contributor_type,status,source) VALUES($1,$1,$2,$3,$4)',[ids[i],'individual','active','test3_capacity_matrix']);
    } else {
      for(let i=0;i<ids.length;i++) {
        const row=existing.find(x=>x.person_id===ids[i]);
        if(row.first_name!==names[i][0]||row.last_name!==names[i][1]||row.notes!=='Test3 capacity matrix synthetic fixture')throw Error('Reserved fixture identity differs');
      }
    }
    const capacities=(await db.query("SELECT p.person_id,EXISTS(SELECT 1 FROM contributors c WHERE c.person_id=p.person_id AND c.status='active') contributor,EXISTS(SELECT 1 FROM members m WHERE m.person_id=p.person_id AND m.status='active') participant FROM people p WHERE p.person_id=ANY($1::uuid[])",[ids])).rows;
    for(let i=0;i<ids.length;i++) {
      const row=capacities.find(x=>x.person_id===ids[i]);
      if(row.contributor!==(i!==1)||row.participant!==(i!==0))throw Error('Synthetic capacity shape differs');
    }
    await db.query('COMMIT');result.checks.syntheticFixtures=true;
  } catch(error) {await db.query('ROLLBACK');throw error;} finally {await db.end();}
  browser=await chromium.launch();
  context=await browser.newContext({storageState:new URL('../.auth/reviewer.json',import.meta.url).pathname});
  await isolate(context);await context.tracing.start({screenshots:true,snapshots:true});
  const page=await context.newPage();await page.goto(target.origin+target.app);
  await expect(page.getByRole('button',{name:'Record Cash Donation',exact:true})).toBeVisible();
  const widget=page.locator('[data-widgetname-cy="selDonationMember"]');
  for(let i=0;i<labels.length;i++) {
    const currentLabel=i===0?'Select Contributor, Participant, or Anonymous cash donor':labels[i-1];
    await widget.getByText(currentLabel,{exact:true}).click();
    const option=page.getByText(labels[i],{exact:true});
    await expect(option).toBeVisible({timeout:30000});await expect(option).toHaveCount(1);
    await expect(page.getByText('Synthetic CapacityDual Person (Participant; creates Contributor capacity)',{exact:true})).toHaveCount(0);
    await option.click();await expect(widget).toContainText(labels[i]);
    result.checks[['contributorOnly','participantOnly','dualCapacity'][i]]=true;
  }
  if(JSON.stringify(before)!==JSON.stringify(await counts()))throw Error('Donation or audit data changed during selection');
  result.checks.noCashOrAuditMutation=true;result.passed=true;
} catch(error) {
  result.passed=false;result.errorClass=error.constructor.name;
  await fs.writeFile(path.join(out,'private-error.txt'),String(error));
} finally {
  if(context){await context.tracing.stop({path:path.join(out,'private-trace.zip')});await context.close();}
  if(browser)await browser.close();
  await fs.writeFile(path.join(out,'result.json'),JSON.stringify(result,null,2));
  console.log(JSON.stringify({evidence:out,...result}));
}
if(!result.passed)process.exitCode=1;
