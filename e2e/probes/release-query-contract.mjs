import fs from 'node:fs/promises';
import path from 'node:path';
import {execFileSync} from 'node:child_process';
import assert from 'node:assert/strict';
import {check,connection} from '../database.mjs';
process.umask(0o077);await check();
const source=process.env.E2E_APPSMITH_SOURCE_DIRECTORY,sha=process.env.E2E_APPSMITH_SOURCE_SHA;
if(!source||!/^[a-f0-9]{40}$/.test(sha||'')||!process.env.E2E_SETUP_DIRECTORY)throw Error('Pinned source and private setup required');
if(execFileSync('git',['-C',source,'rev-parse','HEAD'],{encoding:'utf8'}).trim()!==sha||execFileSync('git',['-C',source,'status','--porcelain'],{encoding:'utf8'}).trim())throw Error('Pinned source identity/cleanliness differs');
const texts={};
for(const name of ['qAccessibleStorageLocations','qListFacilitators','qGateCheckAgreement']) {
 const directory=path.join(source,'pages/Sacrament Release/queries',name);
 texts[name]=await fs.readFile(path.join(directory,name+'.txt'),'utf8');
 const metadata=JSON.parse(await fs.readFile(path.join(directory,'metadata.json'),'utf8'));
 assert.equal(metadata.unpublishedAction.actionConfiguration.body,texts[name]);
}
const actor='practitioner@example.com',practitioner='27000000-0000-4000-8000-000000000002';
const members=['27000000-0000-4000-8000-000000000003','27000000-0000-4000-8000-000000000004'];
const agreementIds=['27600000-0000-4000-8000-000000000013','27600000-0000-4000-8000-000000000014'];
const out=path.join(process.env.E2E_SETUP_DIRECTORY,'release-query-contract-'+Date.now());await fs.mkdir(out,{mode:0o700});
const result={scope:'Actual pinned Appsmith SQL; synthetic manual agreement fixtures only, no real signature/provider',sourceCommit:sha,checks:{}};
const {db}=await connection();
const run=(name,member,principal)=>{
 const values={'appsmith.user.email':actor,'this.params.member_id':member,'this.params.practitioner_person_id':principal};const parameters=[];
 const sql=texts[name].replace(/\{\{\s*([^}]+?)\s*\}\}/g,(_,key)=>{if(!Object.hasOwn(values,key.trim()))throw Error('Unexpected source binding');parameters.push(values[key.trim()]);return '$'+parameters.length;});
 return db.query(sql,parameters);
};
try {
 await db.query('BEGIN');await db.query('SELECT pg_advisory_xact_lock(276027)');
 for(let i=0;i<2;i++) {
  await db.query("INSERT INTO member_agreements(member_agreement_id,member_id,signature_method,status,signed_at,review_notes) VALUES($1,$2,'manual','signed','2026-11-29T00:00:00Z','Synthetic release scope fixture - no real signature') ON CONFLICT DO NOTHING",[agreementIds[i],members[i]]);
  const row=(await db.query('SELECT member_id,signature_method,status,review_notes FROM member_agreements WHERE member_agreement_id=$1',[agreementIds[i]])).rows[0];
  assert.deepEqual(row,{member_id:members[i],signature_method:'manual',status:'signed',review_notes:'Synthetic release scope fixture - no real signature'});
 }
 assert.equal((await db.query('SELECT * FROM issue19_sacrament_release_agreement($1)',[members[1]])).rows.length,1);result.checks.unrelatedAgreementActuallyExists=true;
 assert.deepEqual((await run('qAccessibleStorageLocations',members[0],practitioner)).rows,[{storage_location_name:'Synthetic assigned location'}]);
 assert.equal((await run('qAccessibleStorageLocations',members[1],practitioner)).rows.length,0);result.checks.assignedAndUnrelatedCanonicalLocations=true;
 for(const absent of [null,'null','']) {
  assert.equal((await run('qAccessibleStorageLocations',members[1],absent)).rows.length,0);
  assert.equal((await run('qAccessibleStorageLocations',absent,practitioner)).rows.length,0);
  assert.equal((await run('qListFacilitators',absent,undefined)).rows.length,0);
  assert.equal((await run('qGateCheckAgreement',absent,undefined)).rows.length,0);
 }
 result.checks.sqlNullLiteralNullAndEmptyInputs=true;
 assert.equal((await run('qGateCheckAgreement',members[0],undefined)).rows[0]?.member_agreement_id,agreementIds[0]);
 assert.equal((await run('qGateCheckAgreement',members[1],undefined)).rows.length,0);result.checks.agreementActorScope=true;
 await db.query('SAVEPOINT invalid_uuid');let denied=false;
 try{await run('qAccessibleStorageLocations',members[0],'invalid-not-a-uuid');}catch(error){denied=error.code==='22P02';}finally{await db.query('ROLLBACK TO SAVEPOINT invalid_uuid');}
 assert.equal(denied,true);result.checks.otherMalformedUuidsRemainRejected=true;
 await db.query('COMMIT');result.passed=true;
}catch(error){await db.query('ROLLBACK');result.passed=false;result.errorClass=error.constructor.name;await fs.writeFile(path.join(out,'private-error.txt'),String(error));}
finally{await db.end();await fs.writeFile(path.join(out,'result.json'),JSON.stringify(result,null,2));console.log(JSON.stringify({evidence:out,...result}));}
if(!result.passed)process.exitCode=1;
