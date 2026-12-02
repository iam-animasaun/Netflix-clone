pipeline {
    agent { label 'jenkins-agent' }  

    options {
        timeout(time: 60, unit: 'MINUTES')
        disableConcurrentBuilds()
        buildDiscarder(logRotator(numToKeepStr: '10'))
    }

    environment {
        SCANNER_HOME       = tool 'sonar-scanner'
        SONAR_SCANNER_OPTS = '-Xmx512m'
        IMAGE_NAME         = 'netflix'
        REGISTRY           = '192.168.20.90:5000'
    }

    stages {
        stage('Checkout') {
            steps { checkout scm }
        }

        stage('SonarQube Analysis') {
            steps {
                withSonarQubeEnv('sonar-server') {
                    sh '''
                        ${SCANNER_HOME}/bin/sonar-scanner \
                          -Dsonar.projectKey=Netflix \
                          -Dsonar.projectName=Netflix \
                          -Dsonar.sources=src \
                          -Dsonar.javascript.node.maxspace=768
                    '''
                }
            }
        }

        stage('Quality Gate') {
            steps {
                timeout(time: 10, unit: 'MINUTES') {
                    waitForQualityGate abortPipeline: true
                }
            }
        }

        stage('Trivy FS Scan') {
            steps {
                sh 'trivy fs --skip-db-update --scanners vuln,secret --severity HIGH,CRITICAL --exit-code 0 -o trivy-fs.txt .'
            }
        }
        stage('Install Dependencies (for scanning)') {
            steps {
                sh '''
                    docker run --rm --user $(id -u):$(id -g) -e HOME=/tmp \
                      -v "$PWD":/app -w /app node:22-alpine \
                      yarn install --frozen-lockfile --ignore-scripts --network-concurrency 2
                '''
            }
        }

        stage('OWASP Dependency-Check') {
            environment { JAVA_OPTS = '-Xmx1g' }
            steps {
                dependencyCheck additionalArguments: '--scan ./ --noupdate --data /home/jenkins/dc-data --disableYarnAudit --disableNodeAudit --format XML --format HTML',
                                odcInstallation: 'DP-Check'
                dependencyCheckPublisher pattern: '**/dependency-check-report.xml'
            }
        }

        stage('Docker Build') {
            steps {
                withCredentials([string(credentialsId: 'tmdb-api-key', variable: 'TMDB_KEY')]) {
                    sh 'docker build --pull --secret id=tmdb_key,env=TMDB_KEY -t ${IMAGE_NAME}:${BUILD_NUMBER} .'
                }
            }
        }

        stage('Trivy Image Scan') {
            steps {
                sh 'trivy image --skip-db-update --severity HIGH,CRITICAL --ignore-unfixed --exit-code 0 -o trivy-image.txt ${IMAGE_NAME}:${BUILD_NUMBER}'
                sh 'trivy image --skip-db-update --severity CRITICAL --ignore-unfixed --ignorefile .trivy-exceptions --exit-code 1 ${IMAGE_NAME}:${BUILD_NUMBER}'
            }
        }

        stage('Push to Registry') {
            steps {
                sh '''
                    docker tag ${IMAGE_NAME}:${BUILD_NUMBER} ${REGISTRY}/${IMAGE_NAME}:${BUILD_NUMBER}
                    docker push ${REGISTRY}/${IMAGE_NAME}:${BUILD_NUMBER}
                '''
            }
        }
        stage('Deploy (Docker smoke test)') {
            steps {
                sh '''
                    docker rm -f netflix || true
                    docker run -d --name netflix --restart unless-stopped \
                      -p 8081:8080 ${REGISTRY}/${IMAGE_NAME}:${BUILD_NUMBER}
                    sleep 5
                    curl -fsS -o /dev/null http://localhost:8081/
                    docker rmi ${REGISTRY}/${IMAGE_NAME}:$((BUILD_NUMBER-1)) || true
                '''
            }
        }
        stage('Deploy to Kubernetes') {
            steps {
                withCredentials([file(credentialsId: 'k8s-netflix', variable: 'KUBECONFIG')]) {
                    sh '''
                        sed "s|IMAGE_PLACEHOLDER|${REGISTRY}/${IMAGE_NAME}:${BUILD_NUMBER}|" Kubernetes/deployment.yaml | kubectl apply -f -
                        kubectl apply -f Kubernetes/service.yaml
                        kubectl rollout status deployment/netflix --timeout=180s
                    '''
                }
            }
        }
    }

    post {
        always {
            archiveArtifacts artifacts: 'trivy-*.txt, dependency-check-report.*',  allowEmptyArchive: true
            sh 'docker rmi ${IMAGE_NAME}:${BUILD_NUMBER} || true'
            sh 'rm -rf node_modules'
        }
    }
}
