// Cliente mínimo do Supabase (REST, Auth e Storage) sem bibliotecas externas.
(function () {
  var C = window.T2M_CONFIG || {};
  var base = String(C.supabaseUrl || '').replace(/\/$/, '');
  var SKEY = 't2m_admin_sess';
  var sess = null;
  try { sess = JSON.parse(localStorage.getItem(SKEY) || 'null'); } catch (e) {}

  function saveSess(s) {
    sess = s;
    try { s ? localStorage.setItem(SKEY, JSON.stringify(s)) : localStorage.removeItem(SKEY); } catch (e) {}
  }

  async function raw(path, opt) {
    opt = opt || {};
    var h = Object.assign({ apikey: C.supabaseKey }, opt.headers || {});
    if (opt.auth !== false && sess && sess.access_token) h.Authorization = 'Bearer ' + sess.access_token;
    var body = opt.body;
    if (body !== undefined && !(body instanceof Blob)) { h['Content-Type'] = 'application/json'; body = JSON.stringify(body); }
    var r = await fetch(base + path, { method: opt.method || 'GET', headers: h, body: body });
    var t = await r.text(), d = null;
    try { d = t ? JSON.parse(t) : null; } catch (e) { d = t; }
    if (!r.ok) {
      var m = (d && (d.message || d.msg || d.error_description || d.error)) || ('Erro ' + r.status);
      var err = new Error(m); err.status = r.status; throw err;
    }
    return d;
  }

  async function ensureFresh() {
    if (!sess || !sess.refresh_token) return;
    if ((sess.expires_at || 0) * 1000 > Date.now() + 60000) return;
    try {
      var d = await raw('/auth/v1/token?grant_type=refresh_token', { method: 'POST', auth: false, body: { refresh_token: sess.refresh_token } });
      saveSess(d);
    } catch (e) { saveSess(null); throw new Error('Sessão expirada. Entre novamente.'); }
  }

  async function call(path, opt) {
    await ensureFresh();
    return raw(path, opt);
  }

  window.API = {
    configured: base.indexOf('http') === 0,
    base: base,
    get session() { return sess; },
    rest: function (path, opt) { return call('/rest/v1/' + path, opt); },
    rpc: function (fn, args) { return call('/rest/v1/rpc/' + fn, { method: 'POST', body: args, auth: !!sess }); },
    login: async function (email, password) {
      var d = await raw('/auth/v1/token?grant_type=password', { method: 'POST', auth: false, body: { email: email, password: password } });
      saveSess(d); return d;
    },
    logout: function () { saveSess(null); },
    upload: async function (name, blob) {
      await call('/storage/v1/object/produtos/' + name, {
        method: 'POST', body: blob, headers: { 'Content-Type': blob.type || 'image/webp', 'cache-control': '31536000' }
      });
      return base + '/storage/v1/object/public/produtos/' + name;
    },
    removeFile: function (url) {
      var mark = '/storage/v1/object/public/produtos/';
      if (!url || url.indexOf(base + mark) !== 0) return Promise.resolve();
      return call('/storage/v1/object/produtos/' + url.slice((base + mark).length), { method: 'DELETE' }).catch(function () {});
    }
  };

  window.BRL = function (v) { return Number(v || 0).toLocaleString('pt-BR', { style: 'currency', currency: 'BRL' }); };
  window.esc = function (s) {
    return String(s == null ? '' : s).replace(/[&<>"']/g, function (c) { return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]; });
  };
  // Estoque e sabores (compartilhado pelos catálogos)
  window.flavorsOf = function (p) { return Array.isArray(p && p.flavors) ? p.flavors.filter(function (f) { return f && f.name; }) : []; };
  window.isSoldOut = function (p) { var f = flavorsOf(p); return !!p.sold_out || (f.length > 0 && !f.some(function (x) { return x.available !== false; })); };
  window.cartKey = function (id, f) { return id + '|' + (f || ''); };
  window.splitKey = function (k) { k = String(k); var i = k.indexOf('|'); return i < 0 ? [k, ''] : [k.slice(0, i), k.slice(i + 1)]; };
  window.itemOk = function (p, f) { var fl = flavorsOf(p); if (!p || isSoldOut(p)) return false; if (!fl.length) return !f; return fl.some(function (x) { return x.name === f && x.available !== false; }); };
  window.stockHTML = function (p, sel) {
    if (isSoldOut(p)) return '<div class="esgmsg">Produto indisponível no momento</div>';
    var fl = flavorsOf(p); if (!fl.length) return '';
    return '<label class="flv"><span>Escolha o sabor</span><select data-a="flv" aria-label="Escolha o sabor"><option value="">Escolha o sabor</option>' +
      fl.map(function (f) { var ok = f.available !== false; return '<option value="' + esc(f.name) + '"' + (ok ? '' : ' disabled') + (ok && f.name === sel ? ' selected' : '') + '>' + (ok ? '🟢 ' : '🔴 ') + esc(f.name) + (ok ? '' : ' — Esgotado') + '</option>'; }).join('') +
      '</select></label>';
  };
  window.orderText = function (o) {
    if (o.channel === 'varejo') {
      var R = ['🟠 *T2M SUPLEMENTOS*', '', '🛒 *NOVO PEDIDO DE VAREJO*', '', 'Nome do cliente: ' + o.customer, '', '*Produtos escolhidos:*', ''];
      (o.items || []).forEach(function (i) {
        R.push('• ' + i.name + (i.flavor ? ' — ' + i.flavor : ''));
        R.push('Quantidade: ' + i.qty + ' | Valor unitário: ' + BRL(i.price) + ' | Subtotal: ' + BRL(i.subtotal));
        R.push('');
      });
      R.push('📦 Quantidade total: ' + o.units + (o.units == 1 ? ' unidade' : ' unidades'));
      R.push('💰 *Valor total do pedido: ' + BRL(o.total) + '*');
      R.push('');
      R.push('Aguardando confirmação do atendimento.');
      R.push('A entrega e o pagamento serão combinados pelo WhatsApp.');
      return R.join('\n');
    }
    var L =['🟠 *T2M SUPLEMENTOS ATACADO*', '', '📋 *NOVO PEDIDO*', '', 'Cliente: ' + o.customer, ''];
    (o.items || []).forEach(function (i) {
      L.push('• ' + i.name + (i.flavor ? ' — ' + i.flavor : ''));
      L.push(i.qty + (i.qty == 1 ? ' unidade' : ' unidades') + ' x ' + BRL(i.price) + ' = ' + BRL(i.subtotal));
      L.push('');
    });
    L.push('📦 Total: ' + o.units + (o.units == 1 ? ' unidade' : ' unidades'));
    L.push('');
    L.push('💰 *Valor total: ' + BRL(o.total) + '*');
    return L.join('\n');
  };
})();
