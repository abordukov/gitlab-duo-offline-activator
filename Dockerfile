FROM ruby:bookworm
WORKDIR /license-generator
COPY ./ ./
RUN <<EOF
gem install gitlab-license
EOF
VOLUME /license-generator/build
ENV LICENSE_NAME="Tim Cook"
ENV LICENSE_COMPANY="Apple Computer, Inc."
ENV LICENSE_EMAIL="tcook@apple.com"
ENV LICENSE_PLAN="ultimate"
ENV LICENSE_USER_COUNT="2147483647"
ENV LICENSE_EXPIRE_YEAR="2500"

# Fork additions for offline Duo Enterprise activation.
# Defaults preserve upstream behavior (Duo block disabled, cloud licensing off).
ENV LICENSE_ACTIVE_USER_COUNT=""
ENV LICENSE_DUO_SEATS="0"
ENV LICENSE_DUO_STARTED_ON="2026-01-01"
ENV LICENSE_DUO_EXPIRES_ON="2030-01-01"
ENV LICENSE_DUO_PURCHASE_XID="A-S00000001"
ENV LICENSE_ENABLE_CLOUD_LICENSING="false"
ENV LICENSE_ENABLE_OFFLINE_CLOUD_LICENSING="false"

CMD [ "./make.sh" ]