/* Motor del dominó dominicano para jugar contra la máquina sin internet (2 jugadores).
   Sigue las mismas reglas que las funciones del servidor (supabase/esquema.sql y sus migraciones),
   para que la mesa en línea y la mesa contra la máquina se comporten igual. */
(function (root) {
  'use strict';

  const META_DEF = 200;
  const TODAS = [];
  for (let a = 0; a <= 6; a++) for (let b = a; b <= 6; b++) TODAS.push([a, b]);

  const suma = f => f[0] + f[1];
  const sumaMano = m => m.reduce((t, f) => t + suma(f), 0);
  const igual = (f, a, b) => (f[0] === a && f[1] === b) || (f[0] === b && f[1] === a);
  const indiceDe = (mano, a, b) => mano.findIndex(f => igual(f, a, b));
  const err = error => ({ ok: false, error });

  function barajarMazo() {
    const m = TODAS.map(f => f.slice());
    for (let i = m.length - 1; i > 0; i--) {
      const j = Math.floor(Math.random() * (i + 1));
      const t = m[i]; m[i] = m[j]; m[j] = t;
    }
    return m;
  }

  // Salida de la primera mano: el doble más alto entre las dos manos (igual que el servidor).
  function salidaInicial(st) {
    let mejor = null;
    st.manos.forEach((mano, seat) => mano.forEach(f => {
      const k = [f[0] === f[1] ? 1 : 0, suma(f), Math.max(f[0], f[1])];
      const gana = !mejor || k[0] > mejor.k[0] ||
        (k[0] === mejor.k[0] && (k[1] > mejor.k[1] || (k[1] === mejor.k[1] && k[2] > mejor.k[2])));
      if (gana) mejor = { seat, f: f.slice(), k };
    }));
    return mejor;
  }

  function repartir(st) {
    const primera = st.mano_num === 0;
    const sigSale = st.resumen ? st.resumen.siguiente_sale : 0;
    const mazo = barajarMazo();
    st.manos = [mazo.slice(0, 7), mazo.slice(7, 14)];
    st.pila = st.con_pila ? mazo.slice(14) : [];
    st.mano_num += 1;
    st.tablero = []; st.izq = null; st.der = null; st.centro = 0; st.pases = 0; st.ultimo = null;
    st.estado = 'jugando'; st.resumen = null;
    if (primera) {
      const m = salidaInicial(st);
      st.turno = m.seat; st.salida = m.f;
    } else {
      st.turno = sigSale || 0; st.salida = null;
    }
    st.evento = 'Mano ' + st.mano_num + ': sale ' + st.jugadores[st.turno].nombre;
  }

  function cerrar(st, tipo, eq, pts, sale, capi, texto) {
    if (eq !== null && pts > 0) st.puntos['p' + (eq + 1)] += pts;
    const res = {
      tipo, equipo: eq === null ? null : 'p' + (eq + 1), puntos: pts, capicua: capi, siguiente_sale: sale,
      manos: { '0': st.manos[0].map(f => f.slice()), '1': st.manos[1].map(f => f.slice()) }, texto
    };
    if (st.puntos.p1 >= st.meta || st.puntos.p2 >= st.meta) {
      const g = (st.puntos.p1 >= st.meta && st.puntos.p1 >= st.puntos.p2) ? 0 : 1;
      const zap = st.puntos['p' + (2 - g)] === 0;
      st.estado = 'terminada';
      st.ganadas['p' + (g + 1)] += 1;
      if (zap) st.zapateras['p' + (g + 1)] += 1;
      res.partida = { ganador: 'p' + (g + 1), zapatera: zap };
    } else {
      st.estado = 'mano_terminada';
    }
    st.resumen = res;
    st.evento = texto;
  }

  function jugar(st, seat, a, b, lado) {
    if (st.estado !== 'jugando') return err('no_jugando');
    if (st.turno !== seat) return err('no_es_tu_turno');
    if (![a, b].every(v => Number.isInteger(v) && v >= 0 && v <= 6)) return err('ficha');
    const mano = st.manos[seat];
    const idx = indiceDe(mano, a, b);
    if (idx < 0) return err('no_tienes_esa_ficha');
    const f = mano[idx], fa = f[0], fb = f[1];
    let nuevo, capi = false;

    if (!st.tablero.length) {
      if (st.salida && !igual(f, st.salida[0], st.salida[1])) {
        return { ok: false, error: 'debes_salir_con_la_ficha_mayor', ficha: st.salida };
      }
      nuevo = [fa, fb];
      st.tablero = [nuevo]; st.izq = fa; st.der = fb; st.centro = 0;
    } else {
      const fd = fa === st.der || fb === st.der;
      const fi = fa === st.izq || fb === st.izq;
      if (!fd && !fi) return err('no_encaja');
      let derLado;
      if (fd && fi && st.izq !== st.der) {
        if (lado !== 'izq' && lado !== 'der') return err('elige_lado');
        derLado = lado === 'der';
      } else if (lado === 'izq') {
        if (!fi) return err('no_encaja_ese_lado');
        derLado = false;
      } else if (lado === 'der') {
        if (!fd) return err('no_encaja_ese_lado');
        derLado = true;
      } else {
        derLado = fd;
      }
      capi = mano.length === 1 && fa !== fb && fd && fi && st.izq !== st.der && st.capicua;
      if (derLado) {
        nuevo = fa === st.der ? [fa, fb] : [fb, fa];
        st.tablero.push(nuevo); st.der = nuevo[1];
      } else {
        nuevo = fb === st.izq ? [fa, fb] : [fb, fa];
        st.tablero.unshift(nuevo); st.izq = nuevo[0]; st.centro += 1;
      }
    }

    mano.splice(idx, 1);
    st.pases = 0; st.ultimo = seat;
    if (mano.length === 0) {
      const pts = sumaMano(st.manos[1 - seat]) + (capi ? 30 : 0);
      cerrar(st, 'domino', seat, pts, seat, capi,
        (capi ? '🔥 ¡CAPICÚA! ' : '🏆 ¡PEGÓ! ') + st.jugadores[seat].nombre + ' se anota ' + pts + ' puntos');
    } else {
      st.turno = (seat + 1) % 2;
      st.evento = st.jugadores[seat].nombre + ' puso ' + nuevo[0] + '|' + nuevo[1];
    }
    st.version++;
    return { ok: true };
  }

  function pasar(st, seat) {
    if (st.estado !== 'jugando') return err('no_jugando');
    if (st.turno !== seat) return err('no_es_tu_turno');
    if (!st.tablero.length) return err('tienes_que_salir');
    const jugable = f => f[0] === st.izq || f[1] === st.izq || f[0] === st.der || f[1] === st.der;
    if (st.manos[seat].some(jugable)) return err('tienes_ficha');

    const nombre = st.jugadores[seat].nombre;
    const pases = st.pases + 1;
    const inicio = st.pase && st.tablero.length === 1 && st.pases === 0 && st.ultimo !== null;
    let txt = nombre + ' pasó';

    if (st.con_pila && st.pila.length > 0) {            // recarga de la pila hasta encontrar una ficha que sirva
      let robadas = 0, puede = false;
      while (st.pila.length > 0) {
        const f = st.pila.shift();
        st.manos[seat].push(f); robadas++;
        if (jugable(f)) { puede = true; break; }
      }
      if (robadas > 0) txt = nombre + ' recargó ' + robadas + ' de la pila';
      if (puede) {                                      // ya tiene con qué jugar: no pasa
        st.evento = txt; st.version++;
        return { ok: true };
      }
      if (robadas > 0) txt += ' y pasó';
    }

    if (pases >= 2) {                                   // trancue: nadie puede jugar
      const s1 = sumaMano(st.manos[0]), s2 = sumaMano(st.manos[1]);
      const eq = s1 < s2 ? 0 : (s2 < s1 ? 1 : null);
      const pts = eq === null ? 0 : s1 + s2;
      const sale = eq !== null ? eq : (st.ultimo !== null ? st.ultimo : seat);
      cerrar(st, 'trancue', eq, pts, sale, false, eq === null
        ? '🔒 ¡FICHA TRANCÁ! Empate: nadie se anota'
        : '🔒 ¡FICHA TRANCÁ! ' + st.jugadores[eq].nombre + ' gana con ' + Math.min(s1, s2) + ' y se anota ' + pts);
      st.version++;
      return { ok: true };
    }

    if (inicio) {                                       // regla de los 30: quien sacó se anota 30
      const eq = st.ultimo;
      st.puntos['p' + (eq + 1)] += 30;
      txt = '⚡ ¡Regla de los 30! ' + st.jugadores[eq].nombre + ' gana +30';
      if (st.puntos['p' + (eq + 1)] >= st.meta) {
        cerrar(st, 'pase_corrido', eq, 0, st.ultimo, false, txt);
        st.version++;
        return { ok: true };
      }
    }

    st.turno = (seat + 1) % 2; st.pases = pases; st.evento = txt;
    st.version++;
    return { ok: true };
  }

  function barajarFichas(st, seat) {
    if (st.estado !== 'jugando') return err('no_aplica');
    if (st.tablero.length) return err('ya_se_jugo');
    if (st.puntos.p1 >= st.meta || st.puntos.p2 >= st.meta) return err('no_aplica');
    const mazo = barajarMazo();
    st.manos = [mazo.slice(0, 7), mazo.slice(7, 14)];
    st.pila = st.con_pila ? mazo.slice(14) : [];
    if (st.mano_num === 1) {
      const m = salidaInicial(st);
      st.turno = m.seat; st.salida = m.f;
    }
    st.pases = 0;
    st.evento = st.jugadores[seat].nombre + ' barajó las fichas. Sale ' + st.jugadores[st.turno].nombre;
    st.version++;
    return { ok: true };
  }

  function siguiente(st) {
    if (st.estado === 'jugando') return { ok: true };
    if (st.estado !== 'mano_terminada') return err('no_aplica');
    repartir(st); st.version++;
    return { ok: true };
  }

  function nuevaPartida(st) {
    if (st.estado === 'jugando' && st.mano_num === 1) return { ok: true };
    if (st.estado !== 'terminada') return err('no_aplica');
    st.puntos = { p1: 0, p2: 0 }; st.mano_num = 0; st.resumen = null;
    repartir(st); st.version++;
    return { ok: true };
  }

  function puntajeBase(f) {
    let p = suma(f);                      // primero se bajan las fichas más altas
    if (f[0] === f[1]) p += 4;            // los dobles valen más
    return p;
  }

  // La máquina: la jugada con más puntos entre las que puede hacer; si no tiene ninguna, pasa.
  function elegirMaquina(st, seat) {
    seat = seat === undefined ? 1 : seat;
    const mano = st.manos[seat];
    const opciones = [];
    if (!st.tablero.length) {
      mano.forEach(f => {
        if (st.salida && !igual(f, st.salida[0], st.salida[1])) return;
        opciones.push({ f, lado: 'der', puntaje: puntajeBase(f) });
      });
    } else {
      mano.forEach(f => {
        const fd = f[0] === st.der || f[1] === st.der;
        const fi = f[0] === st.izq || f[1] === st.izq;
        if (!fd && !fi) return;
        const capi = mano.length === 1 && f[0] !== f[1] && fd && fi && st.izq !== st.der && st.capicua;
        const lados = (fd && fi && st.izq !== st.der) ? ['der', 'izq'] : [fd ? 'der' : 'izq'];
        lados.forEach(lado => opciones.push({ f, lado, puntaje: puntajeBase(f) + (capi ? 100 : 0) }));
      });
    }
    if (!opciones.length) return { accion: 'pasar' };
    opciones.sort((x, y) => y.puntaje - x.puntaje);
    const o = opciones[0];
    return { accion: 'jugar', a: o.f[0], b: o.f[1], lado: o.lado };
  }

  function nueva(opts) {
    opts = opts || {};
    const st = {
      modo: 'cara_a_cara', meta: opts.meta || META_DEF, pase: opts.pase !== false, capicua: opts.capicua !== false,
      con_pila: !!opts.conPila, estado: 'jugando', tablero: [], izq: null, der: null, centro: 0, turno: 0,
      pases: 0, ultimo: null, puntos: { p1: 0, p2: 0 }, zapateras: { p1: 0, p2: 0 }, ganadas: { p1: 0, p2: 0 },
      evento: '', salida: null, mano_num: 0, pila: [], manos: [[], []], resumen: null, version: 0,
      jugadores: [{ nombre: 'Tú' }, { nombre: 'La máquina' }]
    };
    repartir(st);
    return st;
  }

  // Lo que la app recibe igual que de dom_estado (sin mostrar las fichas del rival).
  function snapshot(st, seat) {
    seat = seat || 0;
    return {
      ok: true, igual: false, version: st.version, codigo: 'LOCAL', modo: st.modo, meta: st.meta,
      pase: st.pase, capicua: st.capicua, con_pila: st.con_pila, pila_n: st.pila.length,
      estado: st.estado, tablero: st.tablero.map(f => f.slice()), centro: st.centro, izq: st.izq, der: st.der,
      turno: st.turno, mano_num: st.mano_num, pases: st.pases,
      puntos: { p1: st.puntos.p1, p2: st.puntos.p2 }, zapateras: { p1: st.zapateras.p1, p2: st.zapateras.p2 },
      ganadas: { p1: st.ganadas.p1, p2: st.ganadas.p2 }, evento: st.evento,
      salida: st.salida ? st.salida.slice() : null, yo: seat, n: 2,
      jugadores: st.jugadores.map((j, i) => ({ asiento: i, nombre: j.nombre, fichas: st.manos[i].length })),
      mi_mano: st.manos[seat].map(f => f.slice()),
      resumen: (st.estado === 'mano_terminada' || st.estado === 'terminada') ? st.resumen : null
    };
  }

  const Motor = {
    nueva, jugar, pasar, barajar: barajarFichas, siguiente, nuevaPartida, elegirMaquina, snapshot
  };
  if (typeof module !== 'undefined' && module.exports) module.exports = Motor;
  else root.Motor = Motor;
})(typeof window !== 'undefined' ? window : globalThis);
