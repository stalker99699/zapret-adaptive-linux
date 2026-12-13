# Changelog

## v1.0.2

- Discord voice: в генерируемый конфиг автоматически добавляется UDP-профиль
  `--filter-udp=19294-19344,50000-50100 --filter-l7=discord,stun` с
  `--dpi-desync-fake-discord` / `--dpi-desync-fake-stun` на базе
  `ACTIVE_DISCORD_UDP.bin`.
- `NFQWS_PORTS_UDP` теперь пишется в `generated.conf` и автоматически
  расширяется голосовыми портами Discord. Это исправляет ошибку
  «маршрут не установлен» при подключении к голосовому каналу.

## v1.0.1

- QUIC/UDP: при сборке конфигурации в UDP/443-профили автоматически
  добавляется `--dpi-desync-fake-quic` с payload
  `quic_initial_www_google_com.bin` из кэша Flowseal, если файл доступен.
  Это исправляет видео YouTube и часть CDN-загрузок по HTTP/3.
- Discord: в список `groups/discord.txt` добавлены CDN-домены
  `cdn.discordapp.com`, `discordapp.net`, `media.discordapp.net`,
  `images-ext-1.discordapp.net`, `images-ext-2.discordapp.net`.
- README: добавлен раздел про QUIC/UDP и диагностику HTTP/3.
