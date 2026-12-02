# A throwaway Samba server for live tests: one share with snapshots (plain folders) and a recycle folder.
FROM alpine:3.22
# coreutils: its cp carries extended attributes into a snapshot folder.
RUN apk add --no-cache samba samba-common-tools coreutils attr
RUN adduser -D -H tester && printf 'smb-history\nsmb-history\n' | smbpasswd -s -a tester \
    && mkdir -p /share /snaps && chown tester /share /snaps
COPY smb.conf /etc/samba/smb.conf
EXPOSE 445
CMD ["smbd", "--foreground", "--no-process-group", "--debug-stdout"]
