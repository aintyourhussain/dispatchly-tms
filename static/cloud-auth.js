/* Supabase password authentication, account recovery and membership onboarding. */
(()=>{
'use strict';
const $=id=>document.getElementById(id);
let config=null,token=null,mode='signin',busy=false,companyName='',retryAt=0,reviewTimer;
const message=(text,error=true)=>{$('message').textContent=text;$('message').dataset.error=String(error);};
const signupFields=['signup-name','signup-company','signup-title'];
function setSignupFields(visible){
 $('signup-details').hidden=!visible;
 for(const id of signupFields)$(id).disabled=!visible;
 $('signup-name').required=visible;
 $('signup-company').required=visible;
}
function authMessage(error) {
 if(error.status===401)return 'Your session has expired. Please sign in again.';
 if(error.status===403)return 'Your account does not have access to this workspace.';
 if(error.status===404 || error.status===409)return 'This request could not be completed. Check your invitation or agency status.';
 if(error.status===422)return 'Check the information you entered and try again.';
 return 'We couldn’t open your workspace. Please try again.';
}
function emailError(error){
 if(error.status===429||error.code==='over_email_send_rate_limit'){
  retryAt=Date.now()+60000;
  return 'Email sending is temporarily limited. If you already received a confirmation link, use it. Otherwise wait before trying again.';
 }
 if(error.code==='email_address_not_authorized')return 'This email address cannot receive confirmation messages from the current email service. Contact Dispatchly support.';
 if(error.code==='email_not_confirmed')return 'Check your email and confirm your account before signing in.';
 if(error.code==='invalid_credentials'||error.status===400||error.status===401)return 'Check your email and password and try again.';
 return authMessage(error);
}
// Confirmation links may include tokens in a fragment. Never persist them or read them into application state.
if(location.hash.includes('access_token=')||location.hash.includes('error=')){history.replaceState(null,'',location.pathname+location.search);message('Email confirmation returned. Sign in with your email and password.',false);}
async function json(response){const body=await response.json().catch(()=>({}));if(!response.ok){const error=new Error([body.msg,body.error_description,body.detail,body.message].find(x=>typeof x==='string')||`Request failed (${response.status})`);error.status=response.status;error.code=body.error_code||body.code;throw error;}return body;}
function tabs(next){mode=next;$('auth-signin-tab').classList.toggle('active',next==='signin');$('auth-signup-tab').classList.toggle('active',next==='signup');$('auth-heading').textContent=next==='signup'?'Create your account':'Sign in to Dispatchly';$('auth-subtitle').textContent=next==='signup'?'Use your work email to get started.':'Access your agency workspace.';$('login').textContent=next==='signup'?'Create account':'Sign in';$('password').autocomplete=next==='signup'?'new-password':'current-password';$('password').minLength=next==='signup'?8:0;$('password').value='';message('');}
$('auth-signin-tab').onclick=()=>{if(!busy){tabs('signin');setSignupFields(false);}};$('auth-signup-tab').onclick=()=>{if(!busy){tabs('signup');setSignupFields(true);}};
async function provider(path,data,{method='POST',accessToken}={}){
 if(!config)throw Error('Authentication configuration unavailable');
 const headers={apikey:config.publishable_key,'Content-Type':'application/json'};
 if(accessToken)headers.Authorization='Bearer '+accessToken;
 return json(await fetch(config.url+'/auth/v1/'+path,{method,headers,body:JSON.stringify(data),cache:'no-store'}));
}
async function endSession(accessToken){
 if(!accessToken||!config)return;
 try{
  await fetch(config.url+'/auth/v1/logout?scope=local',{method:'POST',headers:{apikey:config.publishable_key,Authorization:'Bearer '+accessToken},cache:'no-store'});
 }catch(_){/* Session already cleared in the application. */}
}
let recoveryToken=null,recoveryRetryAt=0;
function setRecoveryBusy(value){
 busy=value;
 for(const id of ['reset-email','reset-code','reset-send'])$(id).disabled=value||!!recoveryToken;
 for(const id of ['reset-submit','reset-cancel','reset-password','reset-password-confirm'])$(id).disabled=value;
}
function leaveRecovery(){
 const ending=recoveryToken;
 recoveryToken=null;
 $('password-reset-form').reset();
 $('password-reset').hidden=true;
 $('sign-in').hidden=false;
 tabs('signin');setSignupFields(false);
 $('password').focus();
 void endSession(ending);
}
$('open-password-reset').onclick=()=>{
 if(busy||token||config?.password_recovery!==true)return;
 $('sign-in').hidden=true;
 $('password').value='';
 $('password-reset').hidden=false;
 $('reset-email').value=$('email').value.trim();
 $('reset-email').focus();
 message('');
};
$('reset-cancel').onclick=()=>{
 if(busy||$('password-reset').hidden)return;
 leaveRecovery();
 setRecoveryBusy(false);
};
$('reset-send').onclick=async()=>{
 if(busy||$('password-reset').hidden||recoveryToken||!$('reset-email').reportValidity())return;
 if(Date.now()<recoveryRetryAt){message('Please wait before requesting another email.');return;}
 const email=$('reset-email').value.trim();
 const sent='If an account can receive a reset code, check your inbox for the email.';
 setRecoveryBusy(true);
 try{
  await provider('recover',{email});
  recoveryRetryAt=Date.now()+60000;
  message(sent,false);
 }catch(error){
  if(error.status===429||error.code==='over_email_send_rate_limit'||error.code==='over_request_rate_limit'){
   recoveryRetryAt=Date.now()+60000;
   message('Please wait before requesting another code. You can still use a code you already received.');
  }else if(error.code==='user_not_found'||error.code==='email_address_not_authorized'){
   recoveryRetryAt=Date.now()+60000;
   message(sent,false);
  }else message('Password reset email is temporarily unavailable. Please try again shortly.');
 }finally{setRecoveryBusy(false);}
};
$('password-reset-form').addEventListener('submit',async event=>{
 event.preventDefault();
 if(busy||$('password-reset').hidden)return;
 const password=$('reset-password').value;
 if(password!==$('reset-password-confirm').value){
  message('Enter the same new password in both fields.');
  return;
 }
 const email=$('reset-email').value.trim();
 const code=$('reset-code').value;
 setRecoveryBusy(true);
 try{
  if(!recoveryToken){
   const session=await provider('verify',{email,token:code,type:'recovery'});
   if(typeof session.access_token!=='string'||!session.access_token)throw Error('Missing recovery session');
   recoveryToken=session.access_token;
   $('reset-code').value='';
  }
  await provider('user',{password},{method:'PUT',accessToken:recoveryToken});
  $('email').value=email;
  leaveRecovery();
  message('Password updated. Sign in with your new password.',false);
 }catch(error){
  if(!recoveryToken){
   if(error.status===429)message('Too many code attempts. Please wait before trying again.');
   else if(error.status===400||error.status===403||error.status===422||error.code==='otp_expired')
    message('The reset code is invalid or expired. Use the most recent code or request a new one.');
   else message('The code could not be verified. If it no longer works, request a new one.');
  }else if(error.status===401||error.status===403){
   void endSession(recoveryToken);
   recoveryToken=null;
   message('The reset session expired. Request a new code.');
  }else if(error.code==='weak_password'||error.code==='same_password'){
   message('Choose a stronger password that differs from your previous password.');
  }else message('The password change could not be confirmed. Try signing in with your new password or retry here.');
 }finally{setRecoveryBusy(false);}
});
let platformContext=null;
function showOnboarding(memberships=[]){
 $('sign-in').hidden=true;$('onboarding').hidden=false;$('password').value='';
 if(!memberships.length&&!$('new-agency-name').value)$('new-agency-name').value=companyName;
 $('create-agency').hidden=memberships.length>0;$('membership-status').hidden=!memberships.length;$('onboard-refresh').hidden=!memberships.length;
 $('onboarding-heading').textContent=memberships.length?'Workspace access status':'Set up your workspace';
 $('onboarding-description').textContent=memberships.length?'Your memberships are listed below. Check status after an administrator updates your access.':'Apply for a new agency or join an existing agency using a private invitation.';
 const root=$('membership-status');root.replaceChildren();for(const m of memberships){const card=document.createElement('article'),title=document.createElement('strong'),detail=document.createElement('p');title.textContent=m.name;detail.textContent=m.membership_status!=='active'?'Membership inactive':m.review_status==='pending'?'Pending approval':m.review_status==='rejected'?'Application rejected — contact platform support':m.agency_status==='suspended'?'Agency suspended — contact platform support':!m.accessible?'Subscription inactive or expired — contact platform support':'Active';card.append(title,detail);if(m.access_until){const expiry=document.createElement('p');expiry.textContent='Access until: '+new Date(m.access_until).toLocaleString();card.append(expiry);}root.append(card);}
 message(memberships.length?'You don’t have an available workspace right now.':'Submit an application or enter an invitation code.',false);
 if(memberships.some(m=>m.review_status==='pending'&&m.membership_status==='active')){
  reviewTimer=setTimeout(checkPendingReview,30000);
 }
}
async function checkPendingReview(){
 if(!token||$('onboarding').hidden)return;
 if(busy||document.hidden){reviewTimer=setTimeout(checkPendingReview,30000);return;}
 busy=true;
 try{await enter(false,true);}
 catch(e){
  if(token&&!$('onboarding').hidden){
   if(e.status===401){await signOut();message('Your session expired. Sign in to check your application.');}
   else reviewTimer=setTimeout(checkPendingReview,30000);
  }
 }finally{busy=false;}
}
async function enter(workspace=false,background=false){
 clearTimeout(reviewTimer);
 const currentToken=token;
 const status=await json(await fetch('/api/cloud/platform/context',{headers:{Authorization:'Bearer '+token},cache:'no-store'}));
 if(currentToken!==token)return;
 if(typeof status.platform_admin!=='boolean'||!Array.isArray(status.memberships))throw Error('We couldn’t open your workspace. Please try again.');platformContext=status;
 if(background&&!status.platform_admin&&!status.memberships.some(m=>m.accessible)){showOnboarding(status.memberships);return;}
 if(status.platform_admin&&!workspace){window.DispatchlyCloud?.close();$('onboarding').hidden=true;$('sign-in').hidden=false;$('password').value='';await window.DispatchlyPlatform.open({getToken:()=>token,onSignOut:()=>signOut(),hasWorkspace:status.memberships.some(m=>m.accessible),openWorkspace:()=>enter(true).catch(e=>{window.DispatchlyPlatform.close();window.DispatchlyCloud?.close();showOnboarding(status.memberships);message(authMessage(e));})});return;}
 window.DispatchlyPlatform.close();let me;try{me=await json(await fetch('/api/auth/me',{headers:{Authorization:'Bearer '+token},cache:'no-store'}));}catch(e){if(currentToken!==token)return;if(e.status===403){showOnboarding(status.memberships);return;}throw e;}
 if(currentToken!==token)return;
 if(!Array.isArray(me.agencies)||!me.agencies.length){showOnboarding(status.memberships);return;}
 $('onboarding').hidden=true;$('sign-in').hidden=false;$('password').value='';$('invite-code').value='';$('new-agency-name').value='';$('cloud-platform-return').hidden=!status.platform_admin;
 await window.DispatchlyCloud.open({getToken:()=>token,agencies:me.agencies,agencyId:me.agencies[0].id,accountEmail:me.email||'',memberships:status.memberships,onJoin:()=>enter(true),onSignOut:()=>signOut()});message('',false);
}
async function signOut(){document.title='Sign In | Dispatchly TMS';const ending=token;token=null;companyName='';platformContext=null;window.DispatchlyPlatform?.close();window.DispatchlyCloud?.close();$('cloud-platform-return').hidden=true;$('onboarding').hidden=true;$('sign-in').hidden=false;$('password').value='';$('invite-code').value='';$('new-agency-name').value='';$('membership-status').replaceChildren();tabs('signin');setSignupFields(false);message('Signed out.',false);await endSession(ending);}
$('onboard-refresh').onclick=async()=>{if(busy||!token)return;busy=true;$('onboard-refresh').disabled=true;try{await enter();}catch(e){message(authMessage(e));}finally{busy=false;$('onboard-refresh').disabled=false;}};
$('cloud-platform-return').onclick=()=>enter().catch(e=>{window.DispatchlyCloud?.close();message(authMessage(e));});
$('logout').onclick=signOut;$('onboard-logout').onclick=signOut;
$('resend-confirmation').onclick=async()=>{
 if(busy||!$('email').reportValidity())return;
 if(Date.now()<retryAt){message('Please wait before requesting another email.');return;}
 busy=true;$('resend-confirmation').disabled=true;
 try{
  await provider('resend',{type:'signup',email:$('email').value.trim()});
  retryAt=Date.now()+60000;
  message('If this account is awaiting confirmation, check your inbox for the confirmation email.',false);
 }catch(e){message(emailError(e));}
 finally{busy=false;$('resend-confirmation').disabled=false;}
};
$('form').addEventListener('submit',async event=>{event.preventDefault();if(busy)return;busy=true;$('login').disabled=true;message('');try{
 const credentials={email:$('email').value.trim(),password:$('password').value};
 if(mode==='signup'){
  if(Date.now()<retryAt){message('Please wait before requesting another email.');return;}
  const data={full_name:$('signup-name').value.trim(),company_name:$('signup-company').value.trim(),job_title:$('signup-title').value.trim()};
  if(data.full_name.length<2||data.company_name.length<2){message('Enter your full name and company name.');return;}
  await provider('signup',{...credentials,data});
  retryAt=Date.now()+60000;
  for(const id of signupFields)$(id).value='';
  tabs('signin');setSignupFields(false);
  message('Check your email for confirmation, then sign in. If an account already exists, use its password.',false);return;
 }
 const session=await provider('token?grant_type=password',credentials);if(!session.access_token)throw Error('No access token returned');token=session.access_token;
 const company=session.user?.user_metadata?.company_name;
 companyName=typeof company==='string'?company.trim().slice(0,120):'';
 await enter();
 }catch(e){token=null;companyName='';window.DispatchlyPlatform?.close();window.DispatchlyCloud?.close();$('sign-in').hidden=false;$('onboarding').hidden=true;message(emailError(e)||'Sign-in failed');}finally{busy=false;$('login').disabled=false;$('password').value='';}});
for(const [id,path,getBody] of [['create-agency','agency',()=>({name:$('new-agency-name').value.trim()})],['accept-invite','accept',()=>({code:$('invite-code').value.trim()})]]){
 $(id).addEventListener('submit',async e=>{e.preventDefault();if(busy||!token)return;busy=true;const buttons=[...$('onboarding').querySelectorAll('button')];buttons.forEach(b=>b.disabled=true);try{await json(await fetch('/api/cloud/onboarding/'+path,{method:'POST',headers:{Authorization:'Bearer '+token,'Content-Type':'application/json'},body:JSON.stringify(getBody()),cache:'no-store'}));await enter();}catch(error){message(authMessage(error));}finally{busy=false;buttons.forEach(b=>b.disabled=false);}});
}
(async()=>{try{
 config=await json(await fetch('/api/auth/config',{cache:'no-store'}));
 $('open-password-reset').hidden=config.password_recovery!==true;
}catch(_){message('Sign-in is temporarily unavailable. Please try again later.');}})();
})();
