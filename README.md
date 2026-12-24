# MotoCast para iOS

App open-source (GPL-3.0) pensada específicamente para la **QJMotor SRT 450 RX** y otras motos con protocolo **EasyConn / CarbitLink** (CFMOTO, Voge, Zontes, Benelli, KOVE, etc.).

## Qué soluciona frente a MOTO-HUB

- **Solo 2 modos claros y limpios** (sin velocímetro, sin RPM, sin marcha ni datos duplicados del panel inferior fijo de la moto):
  1. **Modo 1 · Compartir pantalla**: proyecta la pantalla completa del iPhone **estirada** para ocupar el 100% del TFT sin franjas negras laterales. Ajustado al reloj real de **30 Hz** de la QJMotor SRT 450 RX (buffer de 2 frames en `RideDaemon`, `H.264 Main` 4.5 Mbps, GOP corto y sockets **POSIX BSD** para latencia mínima y sin pixelación), con accesos rápidos en 1 toque a **Google Maps, Waze, Apple Maps, OsmAnd, DMD2 y Wikiloc**. El selector ReplayKit detecta dinámicamente el Bundle ID re-firmado por AltStore para que **solo aparezca MotoCast** (igual que Carbit Ride).
  2. **Modo 2 · CarPlay (pantalla apagada)**: 5 estilos de mapa gratuitos **sin API key** (**Callejero Oscuro**, **Callejero Claro**, **OpenStreetMap**, **Moto/Trail OpenTopoMap** y **Satélite**), búsqueda y rutas paso a paso nativas con **Apple MapKit** (autocompletado en tiempo real + voz en español), **importación robusta de archivos `.gpx`** (botón **GPX** o *Compartir → Abrir en MotoCast*, con previsualización del track e *Ir al inicio*) y barra inferior compacta (reloj y canción actual). Renderiza en CPU (`CoreGraphics`) y cambia automáticamente de `VideoToolbox` (HW) a `Cisco OpenH264` (CPU) cuando apagas o bloqueas la pantalla del iPhone. También incluye botón **OLED** negro absoluto.
- **Ajustes para el TFT vertical de la QJMotor SRT 450 RX**:
  - Modo de escalado: **Estirar** (por defecto), **Recortar** o **Ajustar**.
  - Slider de **compensación horizontal** (`0.50x` – `2.00x`) para corregir texto/mapa achatado.
  - Márgenes independientes por borde, rotación y presets de resolución.
- **Pestaña Diagnóstico (con guardado persistente)**: guarda la última sesión en disco aunque cierres la app al llegar a casa, mostrando resolución negociada (`MediaCtrlInit`), `supportExtendProtocol`, `MediaCtrlScreenConf`, codificador activo, FPS, frames ReplayKit y botón **Copiar diagnóstico**.

## Instalación en iPhone (AltStore Classic / SideStore)

1. Añade esta fuente en **AltStore Classic** o **SideStore** (`Browse → Sources → +`):
   ```
   https://raw.githubusercontent.com/Kiden450/MotoCast-iOS/main/source.json
   ```
2. Instala **MotoCast** (o descarga `MotoCast-iOS.ipa` directamente desde [Releases](https://github.com/Kiden450/MotoCast-iOS/releases)).
3. **MUY IMPORTANTE**: Cuando AltStore pregunte por las extensiones, pulsa **«Keep App Extensions» / «Mantener extensiones»**. Sin esto, iOS no cargará la extensión `MotoCastBroadcast` para compartir pantalla.
4. En el iPhone, únete al Wi-Fi de la moto desde *Ajustes → Wi-Fi*, abre **MotoCast**, pulsa **Buscar moto** y conecta.

> **Nota sobre cuentas gratuitas de Apple ID:** Con cuenta gratuita de Apple ID la app ocupa 2 App IDs (la app principal + la extensión ReplayKit) y debe refrescarse cada 7 días desde AltStore/SideStore.

## Compilación automática (GitHub Actions)

Cada push a `main` o tag `v*` compila automáticamente en `macos-15`:
1. `RideDaemon.xcframework` a partir de [`vincenzobpt/ridedaemon-lib`](https://github.com/vincenzobpt/ridedaemon-lib) vía `gomobile bind`.
2. `libopenh264.a` (ARM64 iOS) desde [`cisco/openh264`](https://github.com/cisco/openh264).
3. El proyecto Xcode generado con `XcodeGen` (`MotoCast` + `MotoCastBroadcast`).
4. El paquete sin firmar `MotoCast-iOS.ipa`, publicándolo en GitHub Releases y actualizando `source.json`.

## Licencia

GPL-3.0 (ver [LICENSE](LICENSE)). Basado en la librería de protocolo [`ridedaemon-lib`](https://github.com/vincenzobpt/ridedaemon-lib).
