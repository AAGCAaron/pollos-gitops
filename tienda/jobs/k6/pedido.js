// k6 — Los Pollos Hermanos
// Un solo script parametrizado por la variable MODE:
//
//   pedido       (default) menú -> carrito -> checkout contra la Store API de
//                Medusa. Lo usa el CronJob k6-pedidos cada 2 min en horario de
//                servicio para alimentar restaurante_pedidos_total, cocina y
//                lealtad con datos reales.
//   seguimiento  crea unos pedidos en setup() y luego consulta en bucle la
//                página "¿Dónde está mi pedido?" del frontend
//                (frontend -> svc-cocina GET /comandas/:orderId). Demo 3: con
//                CHAOS_ERROR_RATE > 0 genera los 5xx que disparan Errores5xxAltos.
//   navegacion   carga sobre las páginas del frontend para la prueba del HPA
//                (2 -> 5 réplicas al superar 60% de CPU).
//
// Variables (todas opcionales salvo PUBLISHABLE_KEY en pedido/seguimiento):
//   MEDUSA_URL        http://svc-tienda.tienda:9000
//   FRONTEND_URL      http://frontend.tienda:8000
//   PUBLISHABLE_KEY   publishable API key que imprime el Job medusa-seed
//   PEDIDO_PATH       /pedido/{id}     ({id} se reemplaza por el order id)
//   PATHS             /,/store         (rutas del frontend en modo navegacion)
//   VUS, DURATION, ITERATIONS, PEDIDOS_SETUP, SLEEP
//   SHIPPING_OPTION   Para llevar
//
// Copia sincronizada en pollos-gitops/tienda/jobs/k6/pedido.js
// (ver sync-desde-app.sh en esa carpeta). Editar SIEMPRE esta versión.

import http from "k6/http";
import { check, fail, sleep } from "k6";
import { Counter } from "k6/metrics";

const MODE = (__ENV.MODE || "pedido").toLowerCase();
const MEDUSA_URL = (__ENV.MEDUSA_URL || "http://svc-tienda.tienda:9000").replace(/\/$/, "");
const FRONTEND_URL = (__ENV.FRONTEND_URL || "http://frontend.tienda:8000").replace(/\/$/, "");
const PUBLISHABLE_KEY = __ENV.PUBLISHABLE_KEY || "";
const PEDIDO_PATH = __ENV.PEDIDO_PATH || "/pedido/{id}";
const PATHS = (__ENV.PATHS || "/,/store").split(",").map((p) => p.trim()).filter(Boolean);
const SHIPPING_OPTION = __ENV.SHIPPING_OPTION || "Para llevar";
const VUS = parseInt(__ENV.VUS || "1", 10);
const DURATION = __ENV.DURATION || "5m";
const ITERATIONS = parseInt(__ENV.ITERATIONS || "3", 10);
const PEDIDOS_SETUP = parseInt(__ENV.PEDIDOS_SETUP || "3", 10);
const SLEEP = parseFloat(__ENV.SLEEP || "1");

const pedidosCreados = new Counter("pollos_pedidos_creados");
const pedidosFallidos = new Counter("pollos_pedidos_fallidos");

// ─── Escenarios por modo ────────────────────────────────────────────────────
const escenarios = {
  pedido: {
    executor: "shared-iterations",
    vus: VUS,
    iterations: ITERATIONS,
    maxDuration: __ENV.MAX_DURATION || "100s", // < 2 min del schedule del CronJob
    exec: "flujoPedido",
  },
  seguimiento: {
    executor: "constant-vus",
    vus: VUS,
    duration: DURATION,
    exec: "flujoSeguimiento",
  },
  navegacion: {
    executor: "ramping-vus",
    startVUs: 1,
    stages: [
      { duration: "1m", target: VUS },
      { duration: DURATION, target: VUS },
      { duration: "30s", target: 0 },
    ],
    exec: "flujoNavegacion",
  },
};

if (!escenarios[MODE]) {
  throw new Error(`MODE inválido: "${MODE}". Usa pedido | seguimiento | navegacion`);
}

const umbrales = {
  pedido: { checks: ["rate>0.95"], http_req_failed: ["rate<0.05"] },
  // En seguimiento los 5xx son esperados durante el chaos: sin umbral de fallas.
  seguimiento: { http_req_duration: ["p(95)<5000"] },
  navegacion: { http_req_failed: ["rate<0.05"] },
};

export const options = {
  scenarios: { [MODE]: escenarios[MODE] },
  thresholds: umbrales[MODE],
  setupTimeout: "120s",
  summaryTrendStats: ["avg", "p(90)", "p(95)", "max"],
};

// ─── Utilidades HTTP para la Store API de Medusa ───────────────────────────
function headers() {
  return {
    "Content-Type": "application/json",
    "x-publishable-api-key": PUBLISHABLE_KEY,
  };
}

// `name` agrupa las métricas de k6 por patrón de ruta (sin IDs concretos).
function get(path, name) {
  return http.get(`${MEDUSA_URL}${path}`, { headers: headers(), tags: { name } });
}

function post(path, body, name) {
  return http.post(`${MEDUSA_URL}${path}`, JSON.stringify(body || {}), { headers: headers(), tags: { name } });
}

function json(res, campo) {
  try {
    return res.json(campo);
  } catch (_e) {
    return undefined;
  }
}

function aleatorio(lista) {
  return lista[Math.floor(Math.random() * lista.length)];
}

// ─── Catálogo (una vez por ejecución) ───────────────────────────────────────
function cargarCatalogo() {
  if (!PUBLISHABLE_KEY) {
    fail("Falta PUBLISHABLE_KEY (la imprime el Job medusa-seed en su log)");
  }

  const regiones = get("/store/regions", "GET /store/regions");
  check(regiones, { "regiones 200": (r) => r.status === 200 });
  const lista = json(regiones, "regions") || [];
  const region = lista.find((r) => (r.currency_code || "").toLowerCase() === "mxn") || lista[0];
  if (!region) fail("No hay regiones en Medusa: ¿corrió el Job medusa-seed?");

  const productos = get(
    `/store/products?limit=100&region_id=${region.id}&fields=id,title,*variants`,
    "GET /store/products",
  );
  check(productos, { "menú 200": (r) => r.status === 200 });
  const variantes = [];
  for (const p of json(productos, "products") || []) {
    for (const v of p.variants || []) variantes.push(v.id);
  }
  if (variantes.length === 0) fail("El menú no tiene platillos: ¿corrió el Job medusa-seed?");

  return { regionId: region.id, variantes };
}

// ─── Flujo completo: menú -> carrito -> pedido ──────────────────────────────
// Devuelve el id del pedido o null si algún paso falló.
function crearPedido(catalogo) {
  // Menú (lo que vería el cliente al entrar).
  get(`/store/products?limit=24&region_id=${catalogo.regionId}`, "GET /store/products");

  const carrito = post("/store/carts", { region_id: catalogo.regionId }, "POST /store/carts");
  const cartId = json(carrito, "cart.id");
  if (!check(carrito, { "carrito creado": () => Boolean(cartId) })) return null;

  const platillos = 1 + Math.floor(Math.random() * 3);
  for (let i = 0; i < platillos; i++) {
    const item = post(
      `/store/carts/${cartId}/line-items`,
      { variant_id: aleatorio(catalogo.variantes), quantity: 1 + Math.floor(Math.random() * 2) },
      "POST /store/carts/:id/line-items",
    );
    if (!check(item, { "platillo agregado": (r) => r.status === 200 })) return null;
  }

  const n = Math.floor(Math.random() * 1e6);
  const direccion = {
    first_name: "Cliente",
    last_name: `k6-${n}`,
    address_1: "Av. Siempre Viva 742",
    city: "Ciudad de México",
    province: "CDMX",
    postal_code: "06600",
    country_code: "mx",
    phone: "5555555555",
  };
  const datos = post(
    `/store/carts/${cartId}`,
    { email: `k6-${n}@pollos.test`, shipping_address: direccion, billing_address: direccion },
    "POST /store/carts/:id",
  );
  if (!check(datos, { "datos de envío": (r) => r.status === 200 })) return null;

  const opciones = get(`/store/shipping-options?cart_id=${cartId}`, "GET /store/shipping-options");
  const listaOpciones = json(opciones, "shipping_options") || [];
  const opcion = listaOpciones.find((o) => o.name === SHIPPING_OPTION) || listaOpciones[0];
  if (!check(opciones, { "opción de envío": () => Boolean(opcion) })) return null;

  const envio = post(`/store/carts/${cartId}/shipping-methods`, { option_id: opcion.id }, "POST /store/carts/:id/shipping-methods");
  if (!check(envio, { "método de envío": (r) => r.status === 200 })) return null;

  const cobro = post("/store/payment-collections", { cart_id: cartId }, "POST /store/payment-collections");
  const cobroId = json(cobro, "payment_collection.id");
  if (!check(cobro, { "payment collection": () => Boolean(cobroId) })) return null;

  const sesion = post(
    `/store/payment-collections/${cobroId}/payment-sessions`,
    { provider_id: "pp_system_default" },
    "POST /store/payment-collections/:id/payment-sessions",
  );
  if (!check(sesion, { "sesión de pago": (r) => r.status === 200 })) return null;

  const fin = post(`/store/carts/${cartId}/complete`, {}, "POST /store/carts/:id/complete");
  const orderId = json(fin, "type") === "order" ? json(fin, "order.id") : null;
  if (!check(fin, { "pedido confirmado": () => Boolean(orderId) })) return null;
  return orderId;
}

function consultarPedido(orderId) {
  const url = `${FRONTEND_URL}${PEDIDO_PATH.replace("{id}", orderId)}`;
  const res = http.get(url, { tags: { name: `GET ${PEDIDO_PATH.replace("{id}", ":id")}` } });
  check(res, { "seguimiento 200": (r) => r.status === 200 });
  return res;
}

// ─── setup(): se ejecuta una vez ────────────────────────────────────────────
export function setup() {
  if (MODE === "navegacion") return {};
  const catalogo = cargarCatalogo();
  if (MODE === "seguimiento") {
    const pedidos = [];
    for (let i = 0; i < PEDIDOS_SETUP; i++) {
      const id = crearPedido(catalogo);
      if (id) pedidos.push(id);
    }
    if (pedidos.length === 0) fail("No se pudo crear ningún pedido para el seguimiento");
    return { ...catalogo, pedidos };
  }
  return catalogo;
}

// ─── Funciones de escenario ─────────────────────────────────────────────────
export function flujoPedido(datos) {
  const orderId = crearPedido(datos);
  if (orderId) {
    pedidosCreados.add(1);
    if ((__ENV.CONSULTAR_PEDIDO || "false") === "true") {
      sleep(2); // dar tiempo al subscriber order.placed -> svc-cocina
      consultarPedido(orderId);
    }
  } else {
    pedidosFallidos.add(1);
  }
  sleep(SLEEP);
}

export function flujoSeguimiento(datos) {
  consultarPedido(aleatorio(datos.pedidos));
  sleep(SLEEP);
}

export function flujoNavegacion() {
  for (const p of PATHS) {
    const res = http.get(`${FRONTEND_URL}${p}`, { tags: { name: `GET ${p}` } });
    check(res, { "página 200": (r) => r.status === 200 });
  }
  sleep(SLEEP);
}

export default flujoPedido;
