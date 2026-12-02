# Requisitos para el equipo de Apartalo: productos

Fecha: 2 Dic 2026. Pedido por: Keyla (Buddy).

Buddy rediseñó las pantallas de Productos del negocio. Hoy Buddy solo muestra lo que el servidor
de Apartalo guarda: nombre, descripción, estado, una foto del producto (imageUrl) y las
presentaciones (packSize, unit, price, stock, visible, fotos). Estas partes del diseño están
ocultas hasta que el servidor pueda guardarlas:

| Campo que falta | Para qué sirve | Pantalla que lo necesita |
|---|---|---|
| Categoría del producto (Café, Miel, Frutas, Comida, Artesanía, Otro) | Que el viajero sepa qué es y poder filtrar en la ficha | Nuevo producto (paso 2), Editar producto, Lista de productos («Café · 2 presentaciones») |
| Tipo de la presentación (texto corto opcional, ej. «Molido», «En grano») | Distinguir dos presentaciones del mismo tamaño (250 g molido y 250 g en grano) | Nuevo producto (paso 2), Agregar presentación, filas de la lista |
| Forma de entrega por producto: «En la tienda» y/o «Envío» (dos sí/no) | Decir al viajero cómo lo consigue; el pago se coordina por chat | Editar producto («¿Cómo lo consiguen?»), chips de la Lista de productos |
| Varias fotos por producto (hasta 10), con orden y portada | Mostrar el producto completo; la primera es la portada | Nuevo producto (paso 1, «Agrega hasta 10 fotos»), Editar producto («Fotos 2 de 10», arrastrar para ordenar) |
| Subir o cambiar la foto del producto (imageUrl) desde la API | Hoy solo se puede leer; Buddy usa la foto de la primera presentación como portada | Nuevo producto, Editar producto |

## Una pregunta

- Stock «sin límite»: al volver a encender «Hay stock» sin escribir unidades, Buddy manda
  `stock: null` en el PATCH de la presentación. ¿El servidor lo acepta y lo trata como «sin número»?
  Si no, dígannos qué valor usar.

Gracias. Cualquier duda, por el canal de siempre.
