'use strict';
const el = id => document.getElementById(id);
const call = (method, params = {}) =>
  window.webkit.messageHandlers.xtools.postMessage({ v: 1, method, params });
const keys = ['start', 'end'];
const labels = ['第一节上课', '第一节下课'];
const statusText = text => { el('result').textContent = text; };
let sounds = [];

const dayButtons = [...'一二三四五六日'].map((label, i) => {
  const button = document.createElement('button');
  button.type = 'button';
  button.textContent = label;
  button.setAttribute('aria-label', '周' + label);
  button.setAttribute('aria-pressed', String(i < 5));
  button.onclick = () => button.setAttribute('aria-pressed', String(button.getAttribute('aria-pressed') !== 'true'));
  el('days').append(button);
  return button;
});

function formatDuration(sec) {
  const whole = Math.max(1, Math.round(sec || 0));
  const m = Math.floor(whole / 60);
  const s = whole % 60;
  return m ? `${m}分${String(s).padStart(2, '0')}秒` : `${s}秒`;
}

function renderSoundOptions(selected = {}) {
  for (const key of keys) {
    const select = el(key + '-sound');
    const current = selected[key] !== undefined ? (selected[key] || '') : select.value;
    select.textContent = '';
    const def = document.createElement('option');
    def.value = '';
    def.textContent = '系统默认提示音';
    select.append(def);
    for (const s of sounds) {
      const opt = document.createElement('option');
      opt.value = s.id;
      opt.textContent = s.name;
      select.append(opt);
    }
    select.value = sounds.some(s => s.id === current) ? current : '';
  }
}

function renderSoundList() {
  const list = el('sound-list');
  list.textContent = '';
  if (!sounds.length) {
    const empty = document.createElement('li');
    empty.textContent = '尚未导入自定义音频，当前默认使用系统提示音。';
    list.append(empty);
    return;
  }
  for (const s of sounds) {
    const li = document.createElement('li');
    const meta = document.createElement('span');
    meta.className = 'meta';
    meta.textContent = `${s.name}（${formatDuration(s.duration)}）`;
    meta.title = s.name;
    const ops = document.createElement('span');
    ops.className = 'ops';
    const playBtn = document.createElement('button');
    playBtn.type = 'button';
    playBtn.textContent = '试听';
    playBtn.onclick = async () => {
      try {
        await call('weekly.sound.preview', { id: s.id });
        statusText('正在试听 · ' + s.name);
      } catch (err) { statusText('试听失败 · ' + err.message); }
    };
    const delBtn = document.createElement('button');
    delBtn.type = 'button';
    delBtn.textContent = '删除';
    delBtn.onclick = async () => {
      try {
        await call('weekly.sound.remove', { id: s.id });
        sounds = sounds.filter(item => item.id !== s.id);
        renderSoundOptions();
        renderSoundList();
        statusText('已删除铃声 · ' + s.name);
      } catch (err) { statusText('无法删除 · ' + err.message); }
    };
    ops.append(playBtn, delBtn);
    li.append(meta, ops);
    list.append(li);
  }
}

el('pick-sound').onclick = async () => {
  el('pick-sound').disabled = true;
  try {
    const added = await call('weekly.sound.pick');
    if (!added) { statusText('已取消选择音频。'); return; }
    sounds.push(added);
    renderSoundOptions();
    renderSoundList();
    statusText('已导入铃声 · ' + added.name);
  } catch (err) { statusText('导入失败 · ' + err.message); }
  finally { el('pick-sound').disabled = false; }
};

el('stop-sound').onclick = async () => {
  try {
    await call('weekly.sound.stop');
    statusText('已停止播放。');
  } catch (err) { statusText('停止失败 · ' + err.message); }
};

async function sync(clear) {
  const days = dayButtons.flatMap((b, i) => b.getAttribute('aria-pressed') === 'true' ? [i + 1] : []);
  if (!clear && (!days.length || !el('start').value || !el('end').value || el('start').value >= el('end').value)) {
    statusText('请选重复日，并让下课时间晚于上课时间。'); return;
  }
  const rules = clear ? [] : keys.map((id, i) => {
    const sound = el(id + '-sound').value;
    const rule = { id, days, at: el(id).value, title: labels[i] };
    if (sound) rule.sound = sound;
    return rule;
  });
  el('apply').disabled = el('clear').disabled = true;
  try {
    const result = await call('weekly.replace', { zone: 'Asia/Shanghai', rules });
    statusText(result.count ? '已记录每周 ' + result.count + ' 次提醒。' : '已清除本插件的提醒。');
  } catch (error) { statusText('操作未完成 · ' + error.message); }
  finally { el('apply').disabled = el('clear').disabled = false; }
}
el('apply').onclick = () => sync(false);
el('clear').onclick = () => sync(true);

(async () => {
  try {
    sounds = await call('weekly.sound.list');
    const { rules: active, draft = [] } = await call('weekly.list');
    const rules = active.length ? active : draft;
    const selected = {};
    if (rules.length) {
      for (const r of rules) {
        if (keys.includes(r.id)) {
          el(r.id).value = r.at;
          selected[r.id] = r.sound || '';
        }
      }
      dayButtons.forEach((b, i) => b.setAttribute('aria-pressed', String(rules[0].days.includes(i + 1))));
    }
    renderSoundOptions(selected);
    renderSoundList();
    statusText(active.length ? '已读取保存的计划。' : '尚未开启提醒。');
  } catch (error) { statusText('请在支持该接口的宿主中打开。'); }
})();
