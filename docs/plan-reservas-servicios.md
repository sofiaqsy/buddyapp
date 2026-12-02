# Plan: reservas de servicios (para aprobar)

Fecha: 2 Dic 2026. Estado: **propuesta, no implementado**. Decide: Keyla.

## Qué hay hoy

- Un servicio se guarda como un producto de Apartalo con una presentación cuya unidad es
  «por persona», «por grupo», «por noche»… (precio y foto). Nada más.
- La app ya muestra «Productos y servicios», «¿Qué vas a ofrecer?» y «Nuevo servicio» con esos datos.
- Ocultos hasta tener este plan: tipo de servicio, duración, personas por grupo, días y horarios,
  anticipación, qué incluye, punto de encuentro, «1 solicitud nueva» y la tarjeta de solicitud en el chat.

## Datos que necesitamos

Por servicio (ficha del servicio):
- Tipo: Tour, Cata, Taller, Hospedaje, Transporte, Otro.
- Duración: 1 h, 2 h, medio día, día completo u otra (minutos).
- Personas por grupo: mínimo y máximo.
- Horarios semanales: días (L a D) y horas de salida (ej. vie, sáb, dom · 9:00 y 14:00).
- Anticipación mínima para reservar (ej. 1 día).
- Qué incluye (lista corta de textos, opcional).
- Punto de encuentro: «En tu negocio» (una de sus ubicaciones) u otro lugar con mapa.

Por solicitud de reserva:
- Servicio, viajero, negocio, fecha y hora elegidas, número de personas, mensaje opcional.
- Precio mostrado en ese momento (para que no cambie después).
- Estado: `pendiente` → `aceptada` | `propuesta` (el negocio propone otra fecha) | `rechazada` | `vencida`
  (si nadie responde en 24 h) | `cancelada` (por el viajero).
- Fechas: creada, respondida, vence (creada + 24 h).

## Dónde vive

- **Recomendado: buddy-core + Supabase «Buddy»** (tablas nuevas, nuestras). El producto y su precio
  siguen en Apartalo; Buddy guarda solo lo de reservas, unido por `farm_id` + `product_id`.
- **No en Apartalo**: apartalo-core no es nuestro. Si algún día Apartalo quiere estos datos, se lo
  pedimos a su equipo con un documento de requisitos (como `apartalo-requisitos-productos.md`).

Tablas propuestas (Buddy):
- `service_details` (farm_id, product_id, type, duration_min, group_min, group_max, advance_days,
  includes jsonb, meeting_point jsonb, updated_at).
- `service_slots` (id, product_id, weekday 0–6, start_time, active).
- `booking_requests` (id, product_id, farm_id, traveler_uid, slot_date, slot_time, people, message,
  price_snapshot, unit_snapshot, status, proposed_date, proposed_time, expires_at, created_at, responded_at).
- Seguridad: el viajero ve solo sus solicitudes; el negocio solo las de su `farm_id`.

## Endpoints (buddy-core)

- `GET/PUT /api/services/:farmId/:productId/details` — ficha del servicio (dueño escribe, todos leen).
- `GET /api/services/:farmId/:productId/availability?from=&to=` — horarios libres.
- `POST /api/bookings` — el viajero pide (con llave de idempotencia).
- `GET /api/bookings?role=traveler|business&status=` — listas.
- `POST /api/bookings/:id/accept | reject | propose | cancel`.
- Tarea programada cada 15 min: pasa a `vencida` lo pendiente con más de 24 h.

## Chat y avisos

- En el chat aparece una **tarjeta de solicitud** (tablero «ServicioSolicitud»): servicio, fecha,
  hora, personas, precio y botones Aceptar / Proponer otra fecha / Rechazar (solo el negocio).
- Cada cambio de estado deja un mensaje en el chat y actualiza la tarjeta.
- Notificaciones push: nueva solicitud (al negocio), respuesta (al viajero), recordatorio a las 12 h
  sin respuesta (al negocio), vencida (a los dos).

## Qué cambia en la app

- «Nuevo servicio» y su edición: mostrar los campos ocultos y guardarlos en buddy-core.
- Lista: chips de duración, grupo y horario; botón «N solicitudes nuevas».
- Ficha del viajero: «Pedir reserva» abre fecha, hora y personas.
- Chat: la tarjeta de solicitud. Pestaña Negocio: lista de solicitudes.
- Android: lo mismo después de iOS.

## Preguntas abiertas

1. ¿24 h para responder está bien, o depende del negocio?
2. ¿«Por grupo» tiene un máximo de personas o es libre?
3. ¿Hospedaje usa este mismo sistema (noches, check-in) o uno aparte?
4. ¿El viajero puede cancelar una reserva aceptada? ¿Hasta cuándo?
5. ¿Hace falta cupo por horario (varias reservas en la misma salida)?
6. Pagos: seguimos «se coordina por chat», ¿confirmado?

## Pasos (aproximados)

1. Aprobar este plan y responder las preguntas (Keyla).
2. Migración en Supabase «Buddy» y endpoints en buddy-core con pruebas (1–2 semanas).
3. iOS: ficha del servicio completa y lista (1 semana).
4. iOS: pedir reserva, tarjeta en el chat, push (1–2 semanas).
5. Piloto con 2–3 negocios de Villa Rica; luego Android.
