function companionPage({origin, token, read, id, action, value}) {
  if (location.origin !== origin || window !== window.top) return null;
  const secret = /密码|密钥|验证码|安全码|支付|付款|转账|银行卡|证件|凭据|令牌|授权登录|password|passcode|credential|private.key|api.key|secret|one.time|credit.card|payment|[0-9]{6,}|(?:^|\W)(?:pin|otp|cvc|cvv|token|cc-.+)(?:\W|$)/i;
  const clean = s => s.replace(/\s+/g,' ').trim().slice(0,100);
  const visible = el => el.checkVisibility({checkOpacity:true, checkVisibilityCSS:true}) &&
    el.getClientRects().length && !el.closest('[hidden],[inert],[aria-hidden="true"],[contenteditable]');
  const fields = 'input,textarea,select,option,[role=textbox],[contenteditable]';
  const describe = el => {
    if (!el.isConnected || !visible(el) || el.matches(':disabled,[aria-disabled=true]')) return null;
    const link = el.matches('a[href]');
    const edit = el.matches('textarea,input');
    if (edit && (!['text','search','textarea'].includes(el.type) || el.readOnly ||
        !['','off','on'].includes(el.autocomplete))) return null;
    if (link && (el.origin !== origin || el.username || el.password || el.download || el.target && el.target !== '_self')) return null;
    if (el.form && (new URL(el.form.action).origin !== origin ||
        el.form.querySelector('input[type=password],input[autocomplete^="cc-"],input[autocomplete=one-time-code]'))) return null;
    if (el.hasAttribute('formaction') || el.querySelector(fields)) return null;
    const label = el.labels && el.labels[0]?.innerText;
    const name = clean(el.getAttribute('aria-label') || label || el.placeholder || el.innerText || el.title || '');
    if (!name || secret.test([name,el.id,el.name,el.placeholder,label,el.autocomplete,el.href].join(' '))) return null;
    return {type:edit?'文本框':link?'链接':'按钮',name,depth:0,actions:[edit?'fill':'click']};
  };
  if (read) {
    const nodes = [], refs = [];
    for (const el of document.querySelectorAll('a[href],button,textarea,input')) {
      const info = describe(el);
      if (!info) continue;
      nodes.push({...info,id:String(nodes.length)});
      refs.push({el,info:JSON.stringify(info),href:el.href,target:el.form?.action});
      if (nodes.length >= 70) break;
    }
    const walker=document.createTreeWalker(document.body,NodeFilter.SHOW_TEXT);
    let text='', item, count=0;
    while ((item=walker.nextNode()) && count++ < 12000 && text.length < 7000) {
      const el=item.parentElement;
      if (!item.data.trim() || !el || el.closest(fields+',script,style,noscript,svg') || !visible(el)) continue;
      const link=el.closest('a[href]');
      if (link && link.origin!==origin) continue;
      const line=item.data.replace(/\s+/g,' ').trim();
      if (!secret.test(line)) text+=line.slice(0,7000-text.length)+'\n';
    }
    globalThis.snapshot={token,refs,address:location.href};
    return {ok:true,nodes,text:text.trim()};
  }
  const last=globalThis.snapshot;
  delete globalThis.snapshot;
  if (!last || last.token!==token || last.address!==location.href) return null;
  const ref=last.refs[Number(id)];
  if (!ref) return null;
  const el=ref.el, info=describe(el);
  if (!info || info.actions[0]!==action || JSON.stringify(info)!==ref.info ||
      el.href!==ref.href || el.form?.action!==ref.target) return null;
  if (action==='fill') {
    if (!value || value.length>500 || secret.test(value) || /[\u0000-\u001f]|\d{4,}/.test(value)) return null;
    el.value=value;
    el.dispatchEvent(new Event('input',{bubbles:true}));
    el.dispatchEvent(new Event('change',{bubbles:true}));
  } else if (el.matches('a[href]')) return {ok:true, navigate:el.href};
  else if (action==='click') el.click();
  else return null;
  return {ok:true};
}
