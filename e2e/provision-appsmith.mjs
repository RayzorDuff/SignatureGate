// Test-only Appsmith CE v2.4.2 setup via its native datasource/invitation APIs.
// Secrets remain in process memory; never serialize raw responses/configuration.
import fs from 'node:fs/promises';
import path from 'node:path';
import {request} from '@playwright/test';
import {browserTarget} from './safety.mjs';
import {check} from './database.mjs';

class SetupError extends Error {}
const read=async(base,name)=>JSON.parse(await fs.readFile(path.join(base,name),'utf8'));

export async function provision(env=process.env) {
  const {origin}=browserTarget(env);
  if(!['127.0.0.1','localhost'].includes(new URL(origin).hostname))
    throw new SetupError('Provisioning requires the dedicated loopback relay');
  const base=path.resolve(env.E2E_SETUP_DIRECTORY||'');
  if(!env.E2E_SETUP_DIRECTORY || (await fs.readFile(path.join(base,'TEST_ENVIRONMENT'),'utf8')).trim()!=='rootedops-synthetic-e2e')
    throw new SetupError('Marked synthetic setup directory required');
  await check(env);
  const dbURL=new URL(env.E2E_DATABASE_URL);
  if(!env.E2E_DB_PASSWORD || decodeURIComponent(dbURL.password)!==env.E2E_DB_PASSWORD)
    throw new SetupError('Fixture database credentials differ from dedicated datasource');
  const app=await read(base,'application.json');
  if(app.name!=='SignatureGate E2E' || app.isPublic!==false || !/^[a-f0-9]{24}$/.test(app.id))
    throw new SetupError('Expected private imported synthetic application');
  const api=await request.newContext({baseURL:origin,storageState:path.join(base,'admin-api-state.json'),
    extraHTTPHeaders:{Origin:origin,'X-Requested-By':'Appsmith','X-Appsmith-EnvironmentId':'unused_env'}});
  try {
    const liveResponse=await api.get('/api/v1/applications/home',{params:{workspaceId:app.workspaceId}});
    const listing=await liveResponse.json();
    const matches=Array.isArray(listing.data)?listing.data.filter(item=>item.id===app.id):[];
    const live=matches[0];
    if(liveResponse.status()!==200 || matches.length!==1 || live.workspaceId!==app.workspaceId || live.isPublic!==false)
      throw new SetupError('Live private application/workspace identity differs');
    const response=await api.get('/api/v1/datasources',{params:{workspaceId:app.workspaceId}});
    const datasources=await response.json();
    const choices=datasources.data?.filter(s=>s.name==='signaturegate-postgres' && s.workspaceId===app.workspaceId)||[];
    if(response.status()!==200 || choices.length!==1)throw new SetupError('Ambiguous dedicated PostgreSQL datasource');
    const ds=choices[0],old=ds.datasourceStorages?.unused_env;
    if(!old || old.datasourceId!==ds.id)throw new SetupError('Expected CE datasource storage identity');
    const storage={id:old.id,datasourceId:ds.id,environmentId:'unused_env',pluginId:ds.pluginId,workspaceId:app.workspaceId,isConfigured:true,
      datasourceConfiguration:{connection:{mode:'READ_WRITE',ssl:{authType:'DISABLE'}},
        endpoints:[{host:'postgres-e2e',port:5432}],authentication:{authenticationType:'dbAuth',authType:'USERNAME_PASSWORD',
          username:'signaturegate_e2e',password:env.E2E_DB_PASSWORD,databaseName:'signaturegate_e2e'},properties:[]}};
    const tested=await api.post('/api/v1/datasources/test',{data:storage});
    const test=await tested.json();
    await fs.writeFile(path.join(base,'native-datasource-test-'+Date.now()+'.json'),JSON.stringify({httpStatus:tested.status(),result:test.data}),{mode:0o600,flag:'wx'});
    if(tested.status()!==200 || test.data?.success!==true)throw new SetupError('Native synthetic datasource connection test failed');
    const updated=await api.put('/api/v1/datasources/datasource-storages',{data:storage});
    const update=await updated.json();
    if(updated.status()!==200 || update.data?.id!==ds.id || update.data?.datasourceStorages?.unused_env?.isValid!==true)
      throw new SetupError('Synthetic datasource update failed native validation');
    const groups=await read(base,'permission-groups.json');
    const viewers=groups.data?.filter(g=>g.name==='App Viewer - Synthetic\'s apps')||[];
    if(viewers.length!==1)throw new SetupError('Ambiguous synthetic workspace viewer permission group');
    const credentials=await read(base,'appsmith-credentials.json');
    if(credentials.reviewer!=='reviewer@example.com')throw new SetupError('Only the fixed synthetic reviewer may be invited');
    const granted=await api.post('/api/v1/users/invite',{data:{usernames:[credentials.reviewer],permissionGroupId:viewers[0].id}});
    const grant=await granted.json();
    if(granted.status()!==200 || !Array.isArray(grant.data) || !grant.data.some(u=>u.username===credentials.reviewer || u.email===credentials.reviewer))
      throw new SetupError('Native synthetic reviewer grant failed');
    return {privateApplication:true,dedicatedDatabaseMarker:true,nativeDatasourceConnection:true,
      datasourceConfigured:true,reviewerGrant:true,scope:'Provisioning only; real browser acceptance remains separate'};
  } finally {await api.dispose();}
}

if(process.argv[1]===new URL(import.meta.url).pathname) {
  try {console.log(JSON.stringify(await provision()));}
  catch(error) {console.error('Synthetic Appsmith provisioning refused/failed: '+(error instanceof SetupError?error.message:'Unexpected internal failure; inspect private state'));process.exitCode=1;}
}
