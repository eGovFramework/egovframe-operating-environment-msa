package egovframework.com.hello.web;

import com.fasterxml.jackson.databind.JsonNode;
import org.junit.jupiter.api.Nested;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.test.web.client.TestRestTemplate;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.test.context.ActiveProfiles;
import org.springframework.test.context.TestPropertySource;

import static org.assertj.core.api.Assertions.assertThat;
import static org.springframework.boot.test.context.SpringBootTest.WebEnvironment.RANDOM_PORT;

@SpringBootTest(webEnvironment = RANDOM_PORT, properties = {
        "otel.traces.exporter=none", "otel.metrics.exporter=none", "otel.logs.exporter=none"
})
@ActiveProfiles("k8s")
@TestPropertySource(properties = "FORCE_ERROR=false")
class HelloControllerTest {

    private static final String PATH = "/a/b/c/hello";

    @Test
    void returnsGreeting(@Autowired TestRestTemplate client) {
        ResponseEntity<String> response = client.getForEntity(PATH, String.class);

        assertThat(response.getStatusCode()).isEqualTo(HttpStatus.OK);
        assertThat(response.getBody()).isEqualTo("Hello from EgovFramework!");
    }

    @Nested
    @TestPropertySource(properties = "FORCE_ERROR=true")
    class ForcedError {

        @Test
        void returnsServerError(@Autowired TestRestTemplate client) {
            ResponseEntity<JsonNode> response = client.getForEntity(PATH, JsonNode.class);

            assertThat(response.getStatusCode()).isEqualTo(HttpStatus.INTERNAL_SERVER_ERROR);
            assertThat(response.getBody().path("status").asInt()).isEqualTo(500);
            assertThat(response.getBody().path("path").asText()).isEqualTo(PATH);
        }
    }
}
