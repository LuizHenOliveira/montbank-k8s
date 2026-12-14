FROM maven:3.9-eclipse-temurin-17-alpine AS build

WORKDIR /build

COPY pom.xml .
RUN --mount=type=cache,target=/root/.m2 \
    mvn dependency:go-offline -B -q

COPY src ./src
RUN --mount=type=cache,target=/root/.m2 \
    mvn package -DskipTests -B -q

FROM eclipse-temurin:17-jre-alpine

WORKDIR /user

COPY --from=build /build/target/ms-user-0.0.1-SNAPSHOT.jar user.jar

EXPOSE 8082

ENTRYPOINT ["java", "-jar", "user.jar"]
