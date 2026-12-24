if IFS= read -r -p 'Type I AM SURE: ' answer && [[ "$answer" == 'I AM SURE' ]]; then docker ps -aq | xargs -r docker rm -f; else echo CANCELED; fi
