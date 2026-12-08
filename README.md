# Life-OS — Ecosistema de Productividad E2EE & Asistente de IA Multiplataforma

![Flutter](https://img.shields.io/badge/Flutter-Windows_%26_Android-02569B?logo=flutter&logoColor=white)
![Dart](https://img.shields.io/badge/Dart-3.x-0175C2?logo=dart&logoColor=white)
![Supabase](https://img.shields.io/badge/Supabase-PostgreSQL_%2B_RLS-3ECF8E?logo=supabase&logoColor=white)
![Security](https://img.shields.io/badge/Seguridad-AES--256--GCM_%7C_Zero--Knowledge-critical)
![AI](https://img.shields.io/badge/IA_Ag%C3%A9ntica-Gemini_%2B_Groq_(Tool_Calling)-8E75B2)
![Hardware](https://img.shields.io/badge/IoT-ESP32_I2S_%2B_OLED-E7352C?logo=espressif&logoColor=white)

**Life-OS** es una plataforma integral de gestión y productividad personal (*Second Brain*) diseñada bajo una arquitectura **Cloud-Híbrida con Cifrado de Extremo a Extremo (E2EE / Zero-Knowledge)**. Combina una aplicación nativa multiplataforma (**Windows Desktop y Android**), un **agente de IA orientado a acciones deterministas ("Kev")** y un **dispositivo físico de bolsillo basado en ESP32** para operar mediante comandos de voz.

---

## Aspectos Destacados de Ingeniería

* **Privacidad Zero-Knowledge Real (E2EE en Cliente):** Todo contenido sensible (tareas, notas, finanzas, eventos y proyectos) se cifra localmente en el dispositivo antes de salir a la red utilizando **AES-256-GCM** con claves derivadas mediante **PBKDF2-HMAC-SHA256 (100,000 iteraciones)**. El backend en **Supabase (PostgreSQL)** aplica políticas *Row Level Security (RLS)* y solo almacena cargas cifradas ilegibles (`encrypted_data`).
* **Agente de IA Determinista con Failover ("Kev"):** En lugar de respuestas libres propensas a alucinaciones, el motor de IA utiliza **Tool Calling fuertemente tipado** para ejecutar operaciones CRUD reales sobre los módulos del usuario. Integra **Google Gemini** y **Groq** con conmutación por error (*failover*) automática ante límites de cuota (`HTTP 429`), resolución local de entidades y contabilidad en vivo del gasto de tokens (en centavos de dólar).
* **Experiencia Nativa Multiplataforma (Desktop & Mobile):** Construida en **Flutter** con gestión de estado reactiva en **Riverpod**, interfaz adaptativa (escritorio con barra flotante de comandos y móvil *thumb-friendly*), desbloqueo biométrico (**Huella Digital en Android y Windows Hello**), sincronización en tiempo real y notificaciones/alarmas nativas del sistema operativo.
* **Hardware Satélite Autónomo (ESP32 Pocket Assistant):** Dispositivo físico portátil con microcontrolador **ESP32** programado en **C++ (PlatformIO)**, equipado con micrófono digital **I2S (INMP441)**, amplificador DAC **I2S (MAX98357A)**, pantalla **OLED I2C (SSD1306)**, botón físico *Push-to-Talk (PTT)* con despertar desde *Deep Sleep* y telemetría de batería LiPo, conectado a un gateway en **Python** para el pipeline `STT (Whisper) → Kev → TTS`.

---

## Arquitectura del Sistema

```mermaid
flowchart LR
    subgraph Clientes["Clientes Seguros (Cifrado Local E2EE)"]
        WIN["App Windows Desktop\n(Flutter + Windows Hello)"]
        AND["App Android\n(Flutter + Biometría / Alarmas)"]
    end

    subgraph Satelite["Hardware de Bolsillo (IoT)"]
        ESP["ESP32 Pocket Assistant\n(C++ | Audio I2S | OLED | PTT)"]
        GW["Companion Gateway\n(Python HTTP | STT / TTS)"]
        ESP <-->|"WAV PCM 16kHz\nWi-Fi"| GW
    end

    subgraph IA["Orquestación de IA (Kev)"]
        GEMINI["Google Gemini API\n(Tool Calling)"]
        GROQ["Groq Cloud API\n(LLM Failover + Whisper STT)"]
    end

    subgraph Cloud["Persistencia Cloud Zero-Knowledge"]
        SUPA[("Supabase PostgreSQL\nAuth + RLS + Realtime\n(Solo payloads AES-256-GCM)")]
    end

    WIN <-->|"Payloads Cifrados\n(Sync Realtime)"| SUPA
    AND <-->|"Payloads Cifrados\n(Sync Realtime)"| SUPA
    WIN -->|"Intención / Tool Calling"| GEMINI
    AND -->|"Intención / Tool Calling"| GEMINI
    GEMINI -.->|"Failover automático"| GROQ
    GW -->|"Transcripción & Acción"| GROQ
    GW <-->|"Ejecución CRUD"| SUPA
```

---

## Módulos Principales

| Módulo | Capacidades Implementadas |
| :--- | :--- |
| **Hoy (Briefing & Monitor IA)** | Resumen ejecutivo diario asistido por IA, agenda inmediata y monitor en tiempo real del consumo de tokens/costo por proveedor (`Gemini` / `Groq`). |
| **Tareas y Horario Diario** | Gestión de pendientes con prioridades, fechas límite, rutinas recurrentes, alarmas sonoras y notificaciones insistentes hasta completar la tarea. |
| **Notas y Segundo Cerebro** | Captura rápida de apuntes e ideas con fijado (*pinning*), filtros multidimensionales y vinculación directa con proyectos activos. |
| **Proyectos** | Agrupación de metas a mediano/largo plazo asociando tareas y notas con indicadores visuales de progreso. |
| **Calendario** | Visualización unificada de eventos por rango horario, eventos de día completo y entregas programadas. |
| **Finanzas Personales** | Registro cifrado de ingresos y egresos categorizados con balance consolidado. |
| **Asistente Kev (Voz y Texto)** | Barra de comandos global y botón flotante con micrófono para crear, consultar, reprogramar o completar registros usando lenguaje natural. |

---

## Stack Tecnológico

* **Aplicación Multiplataforma:** Flutter, Dart 3, Riverpod, `cryptography` (AES-256-GCM, PBKDF2), `window_manager`, notificaciones nativas Android/Windows y autenticación biométrica.
* **Backend y Base de Datos:** Supabase, PostgreSQL, Row Level Security (RLS), Triggers PL/pgSQL, Supabase Auth y Realtime WebSockets.
* **Inteligencia Artificial:** Google Gemini API, Groq API (LLMs de baja latencia + Whisper STT), esquemas JSON de *Function/Tool Calling*, síntesis de voz (TTS).
* **Firmware e IoT:** C++ / Arduino Framework sobre PlatformIO, ESP32 / ESP32-S3, bus digital de audio I2S con buffers DMA, pantalla OLED SSD1306 (I2C), gestión de energía RTC *Deep Sleep*, y servidor pasarela en Python.

---

## Estructura del Repositorio

```text
Life-OS/
├── life_os/                         # Aplicación multiplataforma Flutter (Windows & Android)
│   ├── lib/
│   │   ├── core/                    # Criptografía E2EE (AES-GCM/PBKDF2), biometría, sync, notificaciones y backups
│   │   └── features/                # Módulos por dominio: ai (Kev), auth, tasks, notes, projects, calendar, finance, settings
│   └── test/                        # Pruebas unitarias de criptografía, biometría, briefing y rastreo de consumo API
├── firmware/                        # Firmware C++ (PlatformIO) para el asistente físico ESP32
│   ├── include/                     # Configuración de pines, buses I2S0/I2S1, OLED I2C y gestión energética
│   ├── src/                         # Drivers I2S DMA, grabador/reproductor WAV, cliente STT/TTS, OLED y NVS
│   └── tools/companion_gateway.py   # Pasarela ligera en Python para transcripción STT, puente con Kev y síntesis TTS
├── supabase/
│   └── migrations/                  # Esquema relacional PostgreSQL Zero-Knowledge, índices y políticas RLS
└── .env.example                     # Plantilla de variables de entorno
```

---

## Configuración y Ejecución Local

### 1. Base de Datos (Supabase)
1. Crea un proyecto en [Supabase](https://supabase.com/) y ejecuta la migración ubicada en `supabase/migrations/20261027_001_initial_schema.sql` desde el editor SQL.
2. Copia `.env.example` a `life_os/.env` y configura tus credenciales (`SUPABASE_URL`, `SUPABASE_ANON_KEY`, `GEMINI_API_KEY`, `GROQ_API_KEY`).

### 2. Aplicación Flutter (Windows / Android)
```bash
cd life_os
flutter pub get
flutter test
flutter run -d windows   # o un dispositivo Android conectado
```

### 3. Hardware Satélite ESP32 y Gateway de Voz
```bash
# 1. Iniciar la pasarela local de voz e IA en Python
python firmware/tools/companion_gateway.py

# 2. Compilar y cargar el firmware al ESP32 con PlatformIO
cd firmware
pio run -e esp32dev -t upload -t monitor
```

---

## Autor

**Dylan Jonael Bohórquez Arreaga**  
Desarrollador de Software | Backend, Automatización e IA Aplicada  
[LinkedIn](https://www.linkedin.com/in/dylanjba) • [GitHub](https://github.com/dylan-d3v)
