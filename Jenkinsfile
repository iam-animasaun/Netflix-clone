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
        stage('Set image tag') {
         steps {
             script {
                 env.IMAGE_TAG = "${env.BUILD_NUMBER}-${env.GIT_COMMIT.take(7)}"
             }
         }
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
                    sh 'docker build --pull --secret id=tmdb_key,env=TMDB_KEY -t ${IMAGE_NAME}:${IMAGE_TAG} .'
                }
            }
        }

        stage('Trivy Image Scan') {
            steps {
                sh 'trivy image --skip-db-update --severity HIGH,CRITICAL --ignore-unfixed --exit-code 0 -o trivy-image.txt ${IMAGE_NAME}:${IMAGE_TAG}'
                sh 'trivy image --skip-db-update --severity CRITICAL --ignore-unfixed --ignorefile .trivy-exceptions --exit-code 1 ${IMAGE_NAME}:${IMAGE_TAG}'
            }
        }

        stage('Push to Registry') {
            steps {
                sh '''
                    docker tag ${IMAGE_NAME}:${IMAGE_TAG} ${REGISTRY}/${IMAGE_NAME}:${IMAGE_TAG}
                    docker push ${REGISTRY}/${IMAGE_NAME}:${IMAGE_TAG}
                '''
            }
        }
        stage('Deploy (Docker smoke test)') {
            steps {
                sh '''
                    docker rm -f netflix || true
                    docker run -d --name netflix --restart unless-stopped \
                      -p 8081:8080 ${REGISTRY}/${IMAGE_NAME}:${IMAGE_TAG}
                    sleep 5
                    curl -fsS -o /dev/null http://localhost:8081/
                '''
            }
        }
    }

    post {
        always {
            archiveArtifacts artifacts: 'trivy-*.txt, dependency-check-report.*',  allowEmptyArchive: true
            sh 'docker rmi ${IMAGE_NAME}:${IMAGE_TAG} || true'
            sh 'rm -rf node_modules'
            emailext to: "${env.NOTIFY_EMAIL}",
                     subject: "[Jenkins] ${env.JOB_NAME} #${env.IMAGE_TAG}: ${currentBuild.currentResult}",
                     body: """Job: ${env.JOB_NAME}
Build: #${env.BUILD_NUMBER}
Result: ${currentBuild.currentResult}
Image tag: ${env.IMAGE_TAG ?: 'n/a'}
Details: ${env.BUILD_URL}""",
                     attachmentsPattern: 'trivy-*.txt'
        }
    }
}
