'use strict';
const el = id => document.getElementById(id);
const call = (method, params = {}) =>
  window.webkit.messageHandlers.xtools.postMessage({ v: 1, method, params });
const keys = ['start','end'];
const labels = ['第一节上课','第一节下课'];
const statusText = text => { el('result').textContent = text; };
const dayButtons = [...'一二三四五六日'].map((label, i) => {
  const button = document.createElement('button');
  button.textContent = label;
  button.setAttribute('aria-label', '周' + label);
  button.setAttribute('aria-pressed', String(i < 5));
  button.onclick = () => button.setAttribute('aria-pressed', String(button.getAttribute('aria-pressed') !== 'true'));
  el('days').append(button);
  return button;
});
async function sync(clear) {
  const days = dayButtons.flatMap((b,i) => b.getAttribute('aria-pressed') === 'true' ? [i+1] : []);
  if (!clear && (!days.length || !el('start').value || !el('end').value || el('start').value >= el('end').value)) {
    statusText('请选重复日，并让下课时间晚于上课时间。'); return;
  }
  const rules = clear ? [] : keys.map((id,i) => ({id, days, at:el(id).value, title:labels[i]}));
  el('apply').disabled = el('clear').disabled = true;
  try {
    const result = await call('weekly.replace', {zone:'Asia/Shanghai',rules});
    statusText(result.count ? '已记录每周 ' + result.count + ' 次提醒。' : '已清除本插件的提醒。');
  } catch (error) { statusText('操作未完成 · ' + error.message); }
  finally { el('apply').disabled = el('clear').disabled = false; }
}
el('apply').onclick = () => sync(false);
el('clear').onclick = () => sync(true);
(async () => {
  try {
    const {rules:active, draft=[]} = await call('weekly.list'); const rules = active.length ? active : draft;
    if (rules.length) {
      for (const r of rules) { if (keys.includes(r.id)) el(r.id).value = r.at; }
      dayButtons.forEach((b,i) => b.setAttribute('aria-pressed', String(rules[0].days.includes(i+1))));
    }
    statusText(active.length ? '已读取保存的计划。' : '尚未开启提醒。');
  } catch (error) { statusText('请在支持该接口的宿主中打开。'); }
})();
