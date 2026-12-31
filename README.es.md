<p align="center">
  <img src="docs/images/icon.png" width="128" height="128" alt="Icono de MacGauge">
</p>
<h1 align="center">MacGauge</h1>
<p align="center">Control de ventiladores y estadísticas en vivo en la barra de menús de tu Mac.</p>
<p align="center"><a href="README.md">English</a> &nbsp; <strong>Español</strong></p>
<p align="center">
  <a href="https://github.com/StevenACZ/MacGauge/releases/latest"><img src="https://img.shields.io/github/v/release/StevenACZ/MacGauge?label=versi%C3%B3n&color=2563eb" alt="Última versión"></a>
  <img src="https://img.shields.io/badge/macOS-13%2B-4b5563?logo=apple&logoColor=white" alt="macOS 13 o posterior">
  <a href="LICENSE"><img src="https://img.shields.io/badge/licencia-MIT-16a34a" alt="Licencia MIT"></a>
  <a href="https://github.com/StevenACZ/MacGauge"><img src="https://img.shields.io/github/stars/StevenACZ/MacGauge?label=estrellas&color=f59e0b" alt="Estrellas en GitHub"></a>
</p>
<p align="center">
  <a href="https://github.com/StevenACZ/MacGauge/releases/latest"><img src="https://img.shields.io/badge/Descargar_para_Mac-2563eb?style=for-the-badge&logo=apple&logoColor=white" alt="Descargar para Mac"></a>
  <a href="https://macgauge.stevenacz.com/es/"><img src="https://img.shields.io/badge/Sitio_web-4b5563?style=for-the-badge" alt="Sitio web"></a>
</p>

<p align="center">
  <img src="docs/images/demo.webp" width="760" alt="El panel de MacGauge pasando del control manual a una curva por temperatura">
</p>

## Funciones

- **Lecturas en vivo:** la temperatura y las RPM de cada ventilador, siempre en la barra de menús.
- **Manual o curva:** fija un porcentaje para todos los ventiladores o dibuja una curva por temperatura que trabaja sola.
- **Horario diario** para cambiar entre Manual y Curva a las horas que elijas. Puedes ajustar un punto a 0 RPM con protección térmica en [equipos compatibles](docs/how-it-works.md#scheduling-and-fan-stops).
- **CPU, memoria y red:** módulos opcionales con gráfico en vivo y panel de detalle.
- **A tu gusto:** separación, largo del gráfico y colores de cada módulo, con vista previa en vivo.
- **Control comprobado:** MacGauge relee cada cambio y te avisa si macOS recupera los ventiladores.
- **Inglés y español:** sigue el idioma del sistema, o eliges uno en Ajustes.

Las Mac sin ventilador, como la MacBook Air, se detectan y se muestran con enfriamiento pasivo.

> **Cuidado:** Controlar los ventiladores puede interferir con la gestión térmica de macOS y, en el peor caso, dañar el equipo. Vigila las temperaturas y vuelve al control automático al terminar. Úsalo bajo tu propio riesgo.

## Instalación

Necesitas una Mac con Apple Silicon (M1 o posterior) y macOS 13 o posterior.

**Descarga:** baja el DMG de la [última versión](https://github.com/StevenACZ/MacGauge/releases/latest), ábrelo y arrastra MacGauge a Aplicaciones. Está firmado y notarizado.

**Homebrew:**

```sh
brew tap stevenacz/tap
brew trust stevenacz/tap
brew install --cask macgauge
```

MacGauge busca versiones nuevas en GitHub cada 30 minutos y cuando tu Mac despierta. Las instalas con un clic y puedes apagar la búsqueda en Ajustes.

## Permisos

- **Monitoreo:** ninguno. MacGauge solo lee hasta que tú decidas otra cosa.
- **Control de ventiladores:** autoriza el asistente una vez en Ajustes > Seguridad. macOS puede pedirte permitirlo en Ítems de inicio.
- Nunca pide acceso de Accesibilidad ni guarda tu contraseña.

## Privacidad

Sin analíticas y sin cuenta. MacGauge se conecta a internet para dos cosas: buscar versiones en GitHub y consultar tu IP pública (con ipify) cuando abres el panel de red.

## Compilar desde el código

```sh
git clone https://github.com/StevenACZ/MacGauge.git
cd MacGauge
make stage
./scripts/build_and_run.sh run
```

`make ci-check` corre el lint, la compilación y las pruebas. `make install-dev` instala una copia firmada en `/Applications` y necesita una identidad Apple Development.

## Más información

- [CLI y modelo de seguridad](docs/cli-and-safety.md) (en inglés)
- [Cómo funciona y sus límites](docs/how-it-works.md) (en inglés)
- [Cambios](CHANGELOG.md), [contribuir](CONTRIBUTING.md) y [seguridad](SECURITY.md) (en inglés)

## Licencia

[MIT](LICENSE)
