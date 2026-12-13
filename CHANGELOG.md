# Changelog

## v1.0.1

- QUIC/UDP: при сборке конфигурации в UDP/443-профили автоматически
  добавляется `--dpi-desync-fake-quic` с payload
  `quic_initial_www_google_com.bin` из кэша Flowseal, если файл доступен.
  Это исправляет видео YouTube и часть CDN-загрузок по HTTP/3.
- Discord: в список `groups/discord.txt` добавлены CDN-домены
  `cdn.discordapp.com`, `discordapp.net`, `media.discordapp.net`,
  `images-ext-1.discordapp.net`, `images-ext-2.discordapp.net`.
- README: добавлен раздел про QUIC/UDP и диагностику HTTP/3.
